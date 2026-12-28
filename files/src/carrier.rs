use std::collections::HashSet;
use std::fmt;

use serde::{Deserialize, Serialize};

use crate::browser::FilePane;
use crate::error::FilesError;
use crate::ids::{
    AttemptId, CarrierId, EndpointLabels, EntryKind, FileVersion, ProfileId, ProjectId, RootId,
};
use crate::path::{RawName, RelPath};

pub const HARD_MAX_CARRIER_ITEMS: usize = 50_000;

/// Memory bounds for a virtual carrier (flash drive).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct CarrierLimits {
    pub max_items: usize,
}

impl Default for CarrierLimits {
    fn default() -> Self {
        Self { max_items: 10_000 }
    }
}

impl CarrierLimits {
    pub fn validate(&self) -> Result<(), FilesError> {
        if self.max_items == 0 || self.max_items > HARD_MAX_CARRIER_ITEMS {
            return Err(FilesError::InvalidLimits(
                "carrier max_items must be within 1..=50_000",
            ));
        }
        Ok(())
    }
}

/// Source server, attempt, project, and root metadata recorded on a virtual carrier.
///
/// Remains private to the local client; never exposed in [`PublicCarrierView`].
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CarrierSource {
    pub profile: ProfileId,
    pub attempt: AttemptId,
    pub project: ProjectId,
    pub root: RootId,
    pub labels: EndpointLabels,
}

impl fmt::Debug for CarrierSource {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CarrierSource")
            .field("profile", &self.profile)
            .field("attempt", &self.attempt)
            .field("project", &self.project)
            .field("root", &self.root)
            .finish()
    }
}

/// Metadata for one regular file placed on the virtual carrier.
///
/// File byte contents are NOT cached on the carrier by default.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct CarrierItem {
    pub source_path: RelPath,
    pub name: RawName,
    pub size: u64,
    pub version: FileVersion,
}

impl CarrierItem {
    pub fn new(source_path: RelPath, version: FileVersion) -> Result<Self, FilesError> {
        let name = source_path
            .file_name()
            .cloned()
            .ok_or(FilesError::InvalidIdentifier(
                "carrier item path must point to a file inside root",
            ))?;
        let size = version.size;
        Ok(Self {
            source_path,
            name,
            size,
            version,
        })
    }
}

impl fmt::Debug for CarrierItem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("CarrierItem")
            .field("path_depth", &self.source_path.depth())
            .field("size", &self.size)
            .field("version", &self.version)
            .finish()
    }
}

/// Summary of how a pane's selection was loaded onto the virtual carrier.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CarrierLoadReport {
    pub loaded_files: usize,
    pub skipped_directories: usize,
    pub skipped_symlinks: usize,
    pub skipped_unknown: usize,
    pub skipped_unknown_size: usize,
}

/// Private client-side state of a virtual flash drive carrying selected file references.
///
/// Stores only source identifiers, relative paths, sizes, and available version
/// fingerprints for regular files. Payload bytes are never cached by default.
pub struct VirtualCarrier {
    id: CarrierId,
    limits: CarrierLimits,
    source: Option<CarrierSource>,
    items: Vec<CarrierItem>,
}

impl VirtualCarrier {
    pub fn new(id: CarrierId, limits: CarrierLimits) -> Result<Self, FilesError> {
        limits.validate()?;
        Ok(Self {
            id,
            limits,
            source: None,
            items: Vec::new(),
        })
    }

    pub const fn id(&self) -> CarrierId {
        self.id
    }

    pub const fn limits(&self) -> CarrierLimits {
        self.limits
    }

    pub fn source(&self) -> Option<&CarrierSource> {
        self.source.as_ref()
    }

    pub fn items(&self) -> &[CarrierItem] {
        &self.items
    }

    pub fn len(&self) -> usize {
        self.items.len()
    }

    pub fn is_empty(&self) -> bool {
        self.items.is_empty()
    }

    /// Always 0 in v1: file contents are streamed directly during transfer rather than cached.
    pub const fn cached_payload_bytes(&self) -> usize {
        0
    }

    /// Checked sum of selected file sizes; returns [`FilesError::SizeOverflow`] on overflow.
    pub fn total_bytes_checked(&self) -> Result<u64, FilesError> {
        let mut total = 0u64;
        for item in &self.items {
            total = total
                .checked_add(item.size)
                .ok_or(FilesError::SizeOverflow)?;
        }
        Ok(total)
    }

    pub fn clear(&mut self) {
        self.source = None;
        self.items.clear();
    }

    /// Loads selected regular files from a bound [`FilePane`].
    ///
    /// Directories, symlinks, unknown entries, and regular files without a known
    /// size are not loaded and are reported in [`CarrierLoadReport`].
    pub fn load_from_pane(&mut self, pane: &FilePane) -> Result<CarrierLoadReport, FilesError> {
        let loc = pane.location().ok_or(FilesError::PaneNotBound)?;
        let mut report = CarrierLoadReport {
            loaded_files: 0,
            skipped_directories: 0,
            skipped_symlinks: 0,
            skipped_unknown: 0,
            skipped_unknown_size: 0,
        };
        let mut items = Vec::new();
        for name in pane.selected_names() {
            let Some(entry) = pane.entry_by_name(name) else {
                continue;
            };
            match &entry.kind {
                EntryKind::Directory => {
                    report.skipped_directories += 1;
                }
                EntryKind::Symlink { .. } => {
                    report.skipped_symlinks += 1;
                }
                EntryKind::Unknown => {
                    report.skipped_unknown += 1;
                }
                EntryKind::RegularFile => {
                    let Some(version) = entry.file_version() else {
                        report.skipped_unknown_size += 1;
                        continue;
                    };
                    if items.len() >= self.limits.max_items {
                        return Err(FilesError::CarrierLimitExceeded {
                            max: self.limits.max_items,
                        });
                    }
                    let path = loc.path.join(entry.name.clone())?;
                    items.push(CarrierItem::new(path, version)?);
                    report.loaded_files += 1;
                }
            }
        }
        if items.is_empty() {
            return Err(FilesError::EmptySelection);
        }
        self.source = Some(CarrierSource {
            profile: loc.profile,
            attempt: loc.attempt,
            project: loc.root.project.clone(),
            root: loc.root.id.clone(),
            labels: loc.labels.clone(),
        });
        self.items = items;
        Ok(report)
    }

    /// Loads an explicit list of regular-file items (for example collected across
    /// multiple subdirectories of one project root).
    pub fn load_explicit(
        &mut self,
        source: CarrierSource,
        items: Vec<CarrierItem>,
    ) -> Result<(), FilesError> {
        if source.attempt.profile() != source.profile {
            return Err(FilesError::AttemptProfileMismatch {
                expected: source.profile,
                actual: source.attempt.profile(),
            });
        }
        if items.is_empty() {
            return Err(FilesError::EmptySelection);
        }
        if items.len() > self.limits.max_items {
            return Err(FilesError::CarrierLimitExceeded {
                max: self.limits.max_items,
            });
        }
        let mut seen = HashSet::with_capacity(items.len());
        for item in &items {
            if !seen.insert(item.source_path.clone()) {
                return Err(FilesError::DuplicateSourceItem);
            }
        }
        self.source = Some(source);
        self.items = items;
        Ok(())
    }

    /// Builds the strictly sanitized public representation for the shared 3D world.
    pub fn public_view(&self) -> PublicCarrierView {
        if self.items.is_empty() {
            PublicCarrierView {
                carrier_id: self.id,
                visual_state: CarrierVisualState::Empty,
                has_items: false,
                progress_percent: None,
                indicator: CarrierIndicator::Off,
            }
        } else {
            PublicCarrierView {
                carrier_id: self.id,
                visual_state: CarrierVisualState::Loaded,
                has_items: true,
                progress_percent: None,
                indicator: CarrierIndicator::ReadyBlue,
            }
        }
    }
}

impl fmt::Debug for VirtualCarrier {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("VirtualCarrier")
            .field("id", &self.id)
            .field("has_source", &self.source.is_some())
            .field("item_count", &self.items.len())
            .field("cached_payload_bytes", &self.cached_payload_bytes())
            .finish()
    }
}

/// High-level visual state of the virtual flash drive shown to other participants.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum CarrierVisualState {
    Empty,
    Loaded,
    Transferring,
    Paused,
    NeedsAttention,
    Completed,
}

/// Non-text visual indicator for the 3D flash drive prop.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum CarrierIndicator {
    Off,
    ReadyBlue,
    ActiveCyan,
    PausedAmber,
    AttentionRed,
    VerifiedGreen,
}

/// Public representation of a virtual carrier in the shared 3D world.
///
/// Structurally contains ZERO string fields, addresses, usernames, project names,
/// file names, paths, or arbitrary strings from the source server.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PublicCarrierView {
    pub carrier_id: CarrierId,
    pub visual_state: CarrierVisualState,
    pub has_items: bool,
    pub progress_percent: Option<u8>,
    pub indicator: CarrierIndicator,
}
