use std::collections::{BTreeMap, HashMap};
use std::fmt;

use serde::{Deserialize, Serialize};

use crate::carrier::{CarrierSource, VirtualCarrier};
use crate::error::FilesError;
use crate::ids::{AttemptId, EndpointLabels, EntryKind, FileVersion, ProfileId, ProjectId, RootId};
use crate::path::{RawName, RelPath};

/// Summary of an existing entry in the destination folder used during conflict planning.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct ExistingDestEntry {
    pub name: RawName,
    pub kind: EntryKind,
    pub version: Option<FileVersion>,
}

impl ExistingDestEntry {
    pub fn regular_file(name: RawName, version: FileVersion) -> Self {
        Self {
            name,
            kind: EntryKind::RegularFile,
            version: Some(version),
        }
    }

    pub fn non_file(name: RawName, kind: EntryKind) -> Self {
        Self {
            name,
            kind,
            version: None,
        }
    }
}

impl fmt::Debug for ExistingDestEntry {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("ExistingDestEntry")
            .field("name", &self.name)
            .field("kind", &self.kind)
            .field("version", &self.version)
            .finish()
    }
}

/// Destination context for building a copy plan.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DestinationContext {
    pub profile: ProfileId,
    pub attempt: AttemptId,
    pub project: ProjectId,
    pub root: RootId,
    pub dir: RelPath,
    pub labels: EndpointLabels,
    /// Available destination bytes if reported by server; `None` means unknown.
    pub free_bytes: Option<u64>,
    pub existing: BTreeMap<RawName, ExistingDestEntry>,
}

impl DestinationContext {
    pub fn new(
        attempt: AttemptId,
        project: ProjectId,
        root: RootId,
        dir: RelPath,
        labels: EndpointLabels,
        free_bytes: Option<u64>,
        existing: BTreeMap<RawName, ExistingDestEntry>,
    ) -> Self {
        Self {
            profile: attempt.profile(),
            attempt,
            project,
            root,
            dir,
            labels,
            free_bytes,
            existing,
        }
    }

    pub fn check_profile(&self, expected: ProfileId) -> Result<(), FilesError> {
        if self.profile != expected {
            return Err(FilesError::AttemptProfileMismatch {
                expected,
                actual: self.profile,
            });
        }
        Ok(())
    }
}

impl fmt::Debug for DestinationContext {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DestinationContext")
            .field("profile", &self.profile)
            .field("attempt", &self.attempt)
            .field("project", &self.project)
            .field("root", &self.root)
            .field("dir", &self.dir)
            .field("free_bytes", &self.free_bytes)
            .field("existing_count", &self.existing.len())
            .finish()
    }
}

/// Result of checking destination capacity against planned non-skipped transfer bytes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SpaceStatus {
    Sufficient {
        required_bytes: u64,
        free_bytes: u64,
    },
    Insufficient {
        required_bytes: u64,
        free_bytes: u64,
        deficit_bytes: u64,
    },
    UnknownFreeSpace {
        required_bytes: u64,
    },
    SizeOverflow,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum PlanConflict {
    None,
    SameSourceAndDestination,
    DuplicateInSelection {
        sibling_indices: Vec<usize>,
    },
    ExistsOnDestination {
        existing_version: Option<FileVersion>,
    },
    BlockedByNonFile {
        existing_kind: EntryKind,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum StaleDecisionReason {
    DestinationVersionChanged,
    DestinationFileAppeared,
    DestinationKindChanged,
}

/// Explicit per-item conflict decision. Default never overwrites existing files.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum ConflictResolution {
    Pending,
    ProceedClean,
    Skip,
    Rename(RawName),
    OverwriteVersion { expected_version: FileVersion },
    StaleDecision { reason: StaleDecisionReason },
}

impl fmt::Debug for ConflictResolution {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Pending => f.write_str("Pending"),
            Self::ProceedClean => f.write_str("ProceedClean"),
            Self::Skip => f.write_str("Skip"),
            Self::Rename(name) => f.debug_tuple("Rename").field(name).finish(),
            Self::OverwriteVersion { expected_version } => f
                .debug_struct("OverwriteVersion")
                .field("expected_version", expected_version)
                .finish(),
            Self::StaleDecision { reason } => f
                .debug_struct("StaleDecision")
                .field("reason", reason)
                .finish(),
        }
    }
}

/// One planned copy operation inside [`TransferPlan`].
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PlanItem {
    pub index: usize,
    pub source_path: RelPath,
    pub source_name: RawName,
    pub target_name: RawName,
    pub size: u64,
    pub is_empty_file: bool,
    pub source_version: FileVersion,
    pub conflict: PlanConflict,
    pub resolution: ConflictResolution,
}

impl PlanItem {
    pub fn is_skipped(&self) -> bool {
        matches!(self.resolution, ConflictResolution::Skip)
    }

    pub fn is_resolved(&self) -> bool {
        matches!(
            (&self.conflict, &self.resolution),
            (_, ConflictResolution::Skip)
                | (PlanConflict::None, ConflictResolution::ProceedClean)
                | (PlanConflict::None, ConflictResolution::Rename(_))
                | (
                    PlanConflict::ExistsOnDestination { .. },
                    ConflictResolution::OverwriteVersion { .. },
                )
        )
    }

    pub fn overwrite_expected_version(&self) -> Option<&FileVersion> {
        match &self.resolution {
            ConflictResolution::OverwriteVersion { expected_version } => Some(expected_version),
            _ => None,
        }
    }
}

impl fmt::Debug for PlanItem {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PlanItem")
            .field("index", &self.index)
            .field("size", &self.size)
            .field("is_empty_file", &self.is_empty_file)
            .field("conflict", &self.conflict)
            .field("resolution", &self.resolution)
            .finish()
    }
}

/// Pre-flight copy plan validating conflicts, disk space, and explicit overwrite approvals.
pub struct TransferPlan {
    source: CarrierSource,
    dest: DestinationContext,
    items: Vec<PlanItem>,
    space: SpaceStatus,
    allow_unknown_free_space: bool,
}

impl TransferPlan {
    pub fn build(carrier: &VirtualCarrier, dest: DestinationContext) -> Result<Self, FilesError> {
        let source = carrier.source().cloned().ok_or(FilesError::CarrierEmpty)?;
        if carrier.is_empty() {
            return Err(FilesError::CarrierEmpty);
        }

        let items: Vec<PlanItem> = carrier
            .items()
            .iter()
            .enumerate()
            .map(|(index, item)| PlanItem {
                index,
                source_path: item.source_path.clone(),
                source_name: item.name.clone(),
                target_name: item.name.clone(),
                size: item.size,
                is_empty_file: item.size == 0,
                source_version: item.version.clone(),
                conflict: PlanConflict::None,
                resolution: ConflictResolution::Pending,
            })
            .collect();

        let mut plan = Self {
            source,
            dest,
            items,
            space: SpaceStatus::SizeOverflow,
            allow_unknown_free_space: false,
        };
        plan.recompute(false);
        Ok(plan)
    }

    pub fn source(&self) -> &CarrierSource {
        &self.source
    }

    pub fn dest(&self) -> &DestinationContext {
        &self.dest
    }

    pub fn items(&self) -> &[PlanItem] {
        &self.items
    }

    pub const fn space_status(&self) -> SpaceStatus {
        self.space
    }

    pub const fn allow_unknown_free_space(&self) -> bool {
        self.allow_unknown_free_space
    }

    pub fn set_allow_unknown_free_space(&mut self, allow: bool) {
        self.allow_unknown_free_space = allow;
    }

    pub fn unresolved_count(&self) -> usize {
        self.items.iter().filter(|i| !i.is_resolved()).count()
    }

    pub fn active_item_count(&self) -> usize {
        self.items.iter().filter(|i| !i.is_skipped()).count()
    }

    /// True only when all conflicts are explicitly resolved and space checks allow starting.
    pub fn is_ready_to_start(&self) -> bool {
        if self.unresolved_count() > 0 {
            return false;
        }
        match self.space {
            SpaceStatus::Sufficient { .. } => true,
            SpaceStatus::UnknownFreeSpace { .. } => self.allow_unknown_free_space,
            SpaceStatus::Insufficient { .. } | SpaceStatus::SizeOverflow => false,
        }
    }

    pub fn resolve_skip(&mut self, index: usize) -> Result<(), FilesError> {
        let item = self
            .items
            .get_mut(index)
            .ok_or(FilesError::InvalidConflictResolution(
                "item index out of bounds",
            ))?;
        item.resolution = ConflictResolution::Skip;
        self.recompute(false);
        Ok(())
    }

    /// Chooses a validated alternative target name for one item and re-validates
    /// against both destination entries and all other planned items.
    pub fn resolve_rename(&mut self, index: usize, new_name: RawName) -> Result<(), FilesError> {
        let item = self
            .items
            .get_mut(index)
            .ok_or(FilesError::InvalidConflictResolution(
                "item index out of bounds",
            ))?;
        item.target_name = new_name.clone();
        item.resolution = ConflictResolution::Rename(new_name);
        self.recompute(false);
        Ok(())
    }

    /// Explicitly permits replacing one specific observed destination file version.
    ///
    /// Forbidden for same-source-and-destination and for non-file entries (directories/symlinks).
    pub fn resolve_overwrite(
        &mut self,
        index: usize,
        expected_version: FileVersion,
    ) -> Result<(), FilesError> {
        let item = self
            .items
            .get(index)
            .ok_or(FilesError::InvalidConflictResolution(
                "item index out of bounds",
            ))?;
        match &item.conflict {
            PlanConflict::SameSourceAndDestination => {
                return Err(FilesError::OverwriteForbiddenSameSourceAndDest);
            }
            PlanConflict::BlockedByNonFile { .. } => {
                return Err(FilesError::OverwriteForbiddenNonFile);
            }
            PlanConflict::DuplicateInSelection { .. } => {
                return Err(FilesError::InvalidConflictResolution(
                    "resolve duplicate target names in selection before overwriting",
                ));
            }
            PlanConflict::ExistsOnDestination { existing_version } => {
                let Some(observed) = existing_version else {
                    return Err(FilesError::InvalidConflictResolution(
                        "cannot confirm overwrite without observed destination file version",
                    ));
                };
                if !observed.matches(&expected_version) {
                    return Err(FilesError::InvalidConflictResolution(
                        "expected version does not match current destination version",
                    ));
                }
            }
            PlanConflict::None => {
                return Err(FilesError::InvalidConflictResolution(
                    "no destination file conflict exists for this item",
                ));
            }
        }
        self.items[index].resolution = ConflictResolution::OverwriteVersion { expected_version };
        self.recompute(false);
        Ok(())
    }

    /// Revalidates all existing decisions after the destination folder listing
    /// or free space changed. Any invalidated approval becomes `StaleDecision`.
    pub fn revalidate_destination(
        &mut self,
        new_existing: BTreeMap<RawName, ExistingDestEntry>,
        new_free_bytes: Option<u64>,
    ) {
        self.dest.existing = new_existing;
        self.dest.free_bytes = new_free_bytes;
        self.recompute(true);
    }

    fn recompute(&mut self, mark_stale_decisions: bool) {
        let mut target_counts: HashMap<RawName, Vec<usize>> = HashMap::new();
        for item in &self.items {
            if !item.is_skipped() {
                target_counts
                    .entry(item.target_name.clone())
                    .or_default()
                    .push(item.index);
            }
        }

        let same_location_root = self.source.profile == self.dest.profile
            && self.source.project == self.dest.project
            && self.source.root == self.dest.root;

        for item in &mut self.items {
            if item.is_skipped() {
                item.conflict = PlanConflict::None;
                continue;
            }

            let target_rel = self.dest.dir.join(item.target_name.clone());
            let is_same_file =
                same_location_root && target_rel.as_ref().is_ok_and(|p| p == &item.source_path);

            let siblings = target_counts
                .get(&item.target_name)
                .map(|v| v.as_slice())
                .unwrap_or(&[]);

            let new_conflict = if is_same_file {
                PlanConflict::SameSourceAndDestination
            } else if siblings.len() > 1 {
                let others = siblings
                    .iter()
                    .copied()
                    .filter(|&i| i != item.index)
                    .collect();
                PlanConflict::DuplicateInSelection {
                    sibling_indices: others,
                }
            } else if let Some(existing) = self.dest.existing.get(&item.target_name) {
                if existing.kind.is_regular_file() {
                    PlanConflict::ExistsOnDestination {
                        existing_version: existing.version.clone(),
                    }
                } else {
                    PlanConflict::BlockedByNonFile {
                        existing_kind: existing.kind.clone(),
                    }
                }
            } else {
                PlanConflict::None
            };

            item.conflict = new_conflict.clone();

            match (&new_conflict, &item.resolution) {
                (PlanConflict::None, ConflictResolution::Pending)
                | (PlanConflict::None, ConflictResolution::StaleDecision { .. })
                | (PlanConflict::None, ConflictResolution::OverwriteVersion { .. }) => {
                    if mark_stale_decisions
                        && matches!(
                            item.resolution,
                            ConflictResolution::OverwriteVersion { .. }
                                | ConflictResolution::StaleDecision { .. }
                        )
                    {
                        if !matches!(item.resolution, ConflictResolution::StaleDecision { .. }) {
                            item.resolution = ConflictResolution::StaleDecision {
                                reason: StaleDecisionReason::DestinationVersionChanged,
                            };
                        }
                    } else if item.target_name == item.source_name {
                        item.resolution = ConflictResolution::ProceedClean;
                    } else {
                        item.resolution = ConflictResolution::Rename(item.target_name.clone());
                    }
                }
                (PlanConflict::None, ConflictResolution::ProceedClean)
                | (PlanConflict::None, ConflictResolution::Rename(_)) => {}
                (
                    PlanConflict::ExistsOnDestination {
                        existing_version: Some(current),
                    },
                    ConflictResolution::OverwriteVersion { expected_version },
                ) => {
                    if !current.matches(expected_version) {
                        item.resolution = ConflictResolution::StaleDecision {
                            reason: StaleDecisionReason::DestinationVersionChanged,
                        };
                    }
                }
                (
                    PlanConflict::ExistsOnDestination { .. },
                    ConflictResolution::ProceedClean | ConflictResolution::Rename(_),
                ) => {
                    if mark_stale_decisions {
                        item.resolution = ConflictResolution::StaleDecision {
                            reason: StaleDecisionReason::DestinationFileAppeared,
                        };
                    } else {
                        item.resolution = ConflictResolution::Pending;
                    }
                }
                (
                    PlanConflict::BlockedByNonFile { .. },
                    ConflictResolution::OverwriteVersion { .. }
                    | ConflictResolution::ProceedClean
                    | ConflictResolution::Rename(_),
                ) => {
                    if mark_stale_decisions {
                        item.resolution = ConflictResolution::StaleDecision {
                            reason: StaleDecisionReason::DestinationKindChanged,
                        };
                    } else {
                        item.resolution = ConflictResolution::Pending;
                    }
                }
                (_, ConflictResolution::StaleDecision { .. }) => {}
                _ => {
                    item.resolution = ConflictResolution::Pending;
                }
            }
        }

        // Checked sum across non-skipped items.
        let mut required = Some(0u64);
        for item in &self.items {
            if !item.is_skipped() {
                required = required.and_then(|acc| acc.checked_add(item.size));
            }
        }
        self.space = match (required, self.dest.free_bytes) {
            (None, _) => SpaceStatus::SizeOverflow,
            (Some(required_bytes), None) => SpaceStatus::UnknownFreeSpace { required_bytes },
            (Some(required_bytes), Some(free_bytes)) if required_bytes <= free_bytes => {
                SpaceStatus::Sufficient {
                    required_bytes,
                    free_bytes,
                }
            }
            (Some(required_bytes), Some(free_bytes)) => SpaceStatus::Insufficient {
                required_bytes,
                free_bytes,
                deficit_bytes: required_bytes - free_bytes,
            },
        };
    }
}

impl fmt::Debug for TransferPlan {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransferPlan")
            .field("item_count", &self.items.len())
            .field("unresolved", &self.unresolved_count())
            .field("space", &self.space)
            .field("ready", &self.is_ready_to_start())
            .finish()
    }
}
