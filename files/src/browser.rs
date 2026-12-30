use std::cmp::Ordering;
use std::collections::{BTreeSet, HashMap, VecDeque};
use std::fmt;

use serde::{Deserialize, Serialize};

use crate::error::FilesError;
use crate::ids::{
    AttemptId, EndpointLabels, EntryKind, FileVersion, OpenDirId, PaneSide, ProfileId, ProjectId,
    ProjectRoot, RequestId, RootId, sanitize_label,
};
use crate::path::{RawName, RelPath};
use crate::preview::{
    ApplyPreviewOutcome, FilePreview, PreviewLimits, PreviewPayload, PreviewRequest,
    PreviewResponse, PreviewState,
};

pub const HARD_MAX_ENTRIES_PER_DIR: usize = 500_000;
pub const HARD_MAX_CACHED_DIRS: usize = 64;
pub const HARD_MAX_CACHED_ENTRIES: usize = 200_000;
pub const HARD_MAX_HISTORY: usize = 256;
pub const HARD_MAX_FILTER_CHARS: usize = 256;

/// Memory and behavior bounds for a single file browser pane.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct PaneLimits {
    pub max_entries_per_dir: usize,
    pub max_cached_dirs: usize,
    pub max_cached_entries_total: usize,
    pub max_history: usize,
    pub max_filter_chars: usize,
    pub page_size: u32,
    pub preview: PreviewLimits,
}

impl Default for PaneLimits {
    fn default() -> Self {
        Self {
            max_entries_per_dir: 200_000,
            max_cached_dirs: 8,
            max_cached_entries_total: 20_000,
            max_history: 64,
            max_filter_chars: 256,
            page_size: 256,
            preview: PreviewLimits::default(),
        }
    }
}

impl PaneLimits {
    pub fn validate(&self) -> Result<(), FilesError> {
        if self.max_entries_per_dir == 0 || self.max_entries_per_dir > HARD_MAX_ENTRIES_PER_DIR {
            return Err(FilesError::InvalidLimits(
                "max_entries_per_dir must be within 1..=500_000",
            ));
        }
        if self.max_cached_dirs > HARD_MAX_CACHED_DIRS {
            return Err(FilesError::InvalidLimits(
                "max_cached_dirs exceeds hard cap (64)",
            ));
        }
        if self.max_cached_entries_total > HARD_MAX_CACHED_ENTRIES {
            return Err(FilesError::InvalidLimits(
                "max_cached_entries_total exceeds hard cap (200_000)",
            ));
        }
        if self.max_history == 0 || self.max_history > HARD_MAX_HISTORY {
            return Err(FilesError::InvalidLimits(
                "max_history must be within 1..=256",
            ));
        }
        if self.max_filter_chars == 0 || self.max_filter_chars > HARD_MAX_FILTER_CHARS {
            return Err(FilesError::InvalidLimits(
                "max_filter_chars must be within 1..=256",
            ));
        }
        if self.page_size == 0 || self.page_size > 10_000 {
            return Err(FilesError::InvalidLimits(
                "page_size must be within 1..=10_000",
            ));
        }
        self.preview.validate()
    }
}

/// One entry reported by a directory listing page.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct DirEntry {
    pub name: RawName,
    pub kind: EntryKind,
    /// `Some(0)` is an explicitly empty 0-byte file; `None` means unknown size.
    pub size: Option<u64>,
    pub modified_unix_secs: Option<i64>,
    pub modified_nanos: Option<u32>,
    pub version_tag: Option<String>,
}

impl DirEntry {
    pub fn directory(name: RawName, modified_unix_secs: Option<i64>) -> Self {
        Self {
            name,
            kind: EntryKind::Directory,
            size: None,
            modified_unix_secs,
            modified_nanos: None,
            version_tag: None,
        }
    }

    pub fn regular_file(name: RawName, size: Option<u64>, modified_unix_secs: Option<i64>) -> Self {
        Self {
            name,
            kind: EntryKind::RegularFile,
            size,
            modified_unix_secs,
            modified_nanos: None,
            version_tag: None,
        }
    }

    pub fn symlink(name: RawName, target_display: Option<String>) -> Self {
        Self {
            name,
            kind: EntryKind::Symlink {
                target_display: target_display.map(|t| sanitize_label(&t, 128)),
            },
            size: None,
            modified_unix_secs: None,
            modified_nanos: None,
            version_tag: None,
        }
    }

    pub fn unknown(name: RawName) -> Self {
        Self {
            name,
            kind: EntryKind::Unknown,
            size: None,
            modified_unix_secs: None,
            modified_nanos: None,
            version_tag: None,
        }
    }

    pub fn with_version_tag(mut self, tag: impl Into<String>) -> Self {
        self.version_tag = Some(tag.into());
        self
    }

    /// Converts a regular file entry with known size into a [`FileVersion`].
    pub fn file_version(&self) -> Option<FileVersion> {
        if !self.kind.is_regular_file() {
            return None;
        }
        let size = self.size?;
        let mut ver = FileVersion::new(size, self.modified_unix_secs);
        if let Some(nanos) = self.modified_nanos {
            ver = ver.with_nanos(nanos);
        }
        if let Some(tag) = &self.version_tag {
            ver = ver.with_tag(tag.clone());
        }
        Some(ver)
    }
}

impl fmt::Debug for DirEntry {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DirEntry")
            .field("name", &self.name)
            .field("kind", &self.kind)
            .field("size", &self.size)
            .field("modified_unix_secs", &self.modified_unix_secs)
            .finish()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SortField {
    Name,
    Size,
    Modified,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum SortOrder {
    Ascending,
    Descending,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct SortSpec {
    pub field: SortField,
    pub order: SortOrder,
    pub dirs_first: bool,
}

impl Default for SortSpec {
    fn default() -> Self {
        Self {
            field: SortField::Name,
            order: SortOrder::Ascending,
            dirs_first: true,
        }
    }
}

/// Opaque server pagination cursor.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PageCursor(pub String);

impl fmt::Debug for PageCursor {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "PageCursor(len={})", self.0.len())
    }
}

/// Typed paginated directory-listing request emitted for CORE's SFTP adapter.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PageRequest {
    pub request_id: RequestId,
    pub open_dir_id: OpenDirId,
    pub attempt: AttemptId,
    pub project: ProjectId,
    pub root: RootId,
    pub path: RelPath,
    pub page_index: u32,
    pub cursor: Option<PageCursor>,
    pub page_size: u32,
}

impl fmt::Debug for PageRequest {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PageRequest")
            .field("request_id", &self.request_id)
            .field("open_dir_id", &self.open_dir_id)
            .field("attempt", &self.attempt)
            .field("page_index", &self.page_index)
            .field("page_size", &self.page_size)
            .finish()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum DirErrorKind {
    NotFound,
    NotADirectory,
    Disconnected,
    SequenceGap,
    EntryLimitExceeded,
    IoError,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub enum StaleReason {
    ConnectionLost,
    AttemptReplaced,
}

/// Adapter payload returned in response to a [`PageRequest`].
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum PagePayload {
    Page {
        entries: Vec<DirEntry>,
        has_more: bool,
        next_cursor: Option<PageCursor>,
        total_hint: Option<usize>,
    },
    PermissionDenied {
        message: String,
    },
    Error {
        kind: DirErrorKind,
        message: String,
    },
}

#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PageResponse {
    pub request_id: RequestId,
    pub open_dir_id: OpenDirId,
    pub attempt: AttemptId,
    pub page_index: u32,
    pub payload: PagePayload,
}

/// Outcome of applying a [`PageResponse`] to a [`FilePane`].
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ApplyPageOutcome {
    Applied,
    IgnoredStaleAttempt,
    IgnoredStaleDir,
    IgnoredStaleRequest,
    IgnoredDuplicatePage,
    SequenceGap { expected: u32, received: u32 },
    EntryLimitExceeded { max: usize },
}

/// Distinct directory listing states surfaced to the client UI.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub enum DirStatus {
    Unbound,
    Loading {
        received_pages: u32,
        received_entries: usize,
    },
    Partial {
        received_pages: u32,
        received_entries: usize,
        total_hint: Option<usize>,
        has_more: bool,
    },
    Ready,
    Empty,
    Stale {
        reason: StaleReason,
        previous_was_complete: bool,
    },
    PermissionDenied {
        message: String,
    },
    Error {
        kind: DirErrorKind,
        message: String,
    },
}

/// Active binding of a file pane to a specific server attempt, project, root, and folder.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PaneLocation {
    pub profile: ProfileId,
    pub attempt: AttemptId,
    pub root: ProjectRoot,
    pub path: RelPath,
    pub labels: EndpointLabels,
}

impl fmt::Debug for PaneLocation {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PaneLocation")
            .field("profile", &self.profile)
            .field("attempt", &self.attempt)
            .field("root", &self.root)
            .field("path", &self.path)
            .finish()
    }
}

/// Result of pressing Back in a file pane.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum BackOutcome {
    AtStart,
    RestoredFromCache {
        scroll_offset: usize,
    },
    ReloadRequired {
        request: PageRequest,
        scroll_offset: usize,
    },
}

/// One visible row in a windowed slice of a directory listing.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct VisibleRow {
    pub visible_index: usize,
    pub raw_name: RawName,
    pub display_name: String,
    pub visually_ambiguous: bool,
    pub disambiguation_tag: Option<String>,
    pub has_invalid_utf8: bool,
    pub has_control_chars: bool,
    pub kind: EntryKind,
    pub size: Option<u64>,
    pub modified_unix_secs: Option<i64>,
    pub is_hidden: bool,
    pub selected: bool,
    pub is_cursor: bool,
}

impl fmt::Debug for VisibleRow {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("VisibleRow")
            .field("visible_index", &self.visible_index)
            .field("kind", &self.kind)
            .field("size", &self.size)
            .field("selected", &self.selected)
            .field("visually_ambiguous", &self.visually_ambiguous)
            .finish()
    }
}

/// Windowed slice of visible rows built in O(limit) without copying the full listing.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PaneWindow {
    pub offset: usize,
    pub total_entries: usize,
    pub total_visible: usize,
    pub rows: Vec<VisibleRow>,
}

const FLAG_HIDDEN: u8 = 1 << 0;
const FLAG_VALID_UTF8: u8 = 1 << 1;
const FLAG_CONTROL_CHARS: u8 = 1 << 2;
const FLAG_PLAIN_SKELETON: u8 = 1 << 3;
const FLAG_AMBIGUOUS: u8 = 1 << 4;

/// Compact 8-byte hot metadata per entry for cache-friendly filtering and sorting.
#[derive(Clone, Copy)]
struct SortKeySpan {
    off: u32,
    len: u16,
    flags: u8,
}

impl SortKeySpan {
    #[inline]
    fn key(self, sort_buf: &str) -> &str {
        let start = self.off as usize;
        &sort_buf[start..start + self.len as usize]
    }

    #[inline]
    fn is_hidden(self) -> bool {
        (self.flags & FLAG_HIDDEN) != 0
    }

    #[inline]
    fn is_valid_utf8(self) -> bool {
        (self.flags & FLAG_VALID_UTF8) != 0
    }

    #[inline]
    fn has_control_chars(self) -> bool {
        (self.flags & FLAG_CONTROL_CHARS) != 0
    }

    #[inline]
    fn is_plain_skeleton(self) -> bool {
        (self.flags & FLAG_PLAIN_SKELETON) != 0
    }

    #[inline]
    fn is_ambiguous(self) -> bool {
        (self.flags & FLAG_AMBIGUOUS) != 0
    }

    #[inline]
    fn mark_ambiguous(&mut self) {
        self.flags |= FLAG_AMBIGUOUS;
    }
}

#[derive(Clone)]
struct StoredEntry {
    entry: DirEntry,
}

impl StoredEntry {
    fn new(entry: DirEntry, sort_buf: &mut String) -> (Self, SortKeySpan, Option<String>) {
        let meta = entry.name.analyze_into_buf(sort_buf);
        let mut flags = 0u8;
        if meta.is_hidden {
            flags |= FLAG_HIDDEN;
        }
        if meta.is_valid_utf8 {
            flags |= FLAG_VALID_UTF8;
        }
        if meta.has_control_chars {
            flags |= FLAG_CONTROL_CHARS;
        }
        if meta.is_plain_skeleton {
            flags |= FLAG_PLAIN_SKELETON;
        }
        let span = SortKeySpan {
            off: meta.sort_off as u32,
            len: meta.sort_len as u16,
            flags,
        };
        (Self { entry }, span, meta.display_override)
    }
}

#[derive(Clone)]
struct HistoryRecord {
    attempt: AttemptId,
    root: ProjectRoot,
    labels: EndpointLabels,
    path: RelPath,
    cursor: Option<RawName>,
    scroll_offset: usize,
}

#[derive(Clone, PartialEq, Eq, Hash)]
struct CacheKey {
    attempt: AttemptId,
    project: ProjectId,
    root: RootId,
    path: RelPath,
}

#[derive(Clone)]
struct CachedListing {
    entries: Vec<StoredEntry>,
    sort_buf: String,
    sort_spans: Vec<SortKeySpan>,
    display_overrides: HashMap<usize, String>,
}

struct BoundedDirCache {
    max_dirs: usize,
    max_total_entries: usize,
    order: VecDeque<CacheKey>,
    map: HashMap<CacheKey, CachedListing>,
    total_entries: usize,
}

impl BoundedDirCache {
    fn new(max_dirs: usize, max_total_entries: usize) -> Self {
        Self {
            max_dirs,
            max_total_entries,
            order: VecDeque::new(),
            map: HashMap::new(),
            total_entries: 0,
        }
    }

    fn can_fit(&self, entry_count: usize) -> bool {
        self.max_dirs > 0 && entry_count <= self.max_total_entries
    }

    fn insert(
        &mut self,
        key: CacheKey,
        entries: Vec<StoredEntry>,
        sort_buf: String,
        sort_spans: Vec<SortKeySpan>,
        display_overrides: HashMap<usize, String>,
    ) {
        if !self.can_fit(entries.len()) {
            return;
        }
        if let Some(old) = self.map.remove(&key) {
            self.total_entries = self.total_entries.saturating_sub(old.entries.len());
            self.order.retain(|k| k != &key);
        }
        while !self.order.is_empty()
            && (self.map.len() >= self.max_dirs
                || self.total_entries + entries.len() > self.max_total_entries)
        {
            if let Some(oldest) = self.order.pop_front()
                && let Some(removed) = self.map.remove(&oldest)
            {
                self.total_entries = self.total_entries.saturating_sub(removed.entries.len());
            }
        }
        if self.total_entries + entries.len() <= self.max_total_entries
            && self.map.len() < self.max_dirs
        {
            self.total_entries += entries.len();
            self.order.push_back(key.clone());
            self.map.insert(
                key,
                CachedListing {
                    entries,
                    sort_buf,
                    sort_spans,
                    display_overrides,
                },
            );
        }
    }

    fn get(&self, key: &CacheKey) -> Option<&CachedListing> {
        self.map.get(key)
    }

    fn remove(&mut self, key: &CacheKey) {
        if let Some(old) = self.map.remove(key) {
            self.total_entries = self.total_entries.saturating_sub(old.entries.len());
            self.order.retain(|k| k != key);
        }
    }

    fn clear_for_attempt(&mut self, attempt: AttemptId) {
        self.order.retain(|k| k.attempt != attempt);
        self.map.retain(|k, _| k.attempt != attempt);
        self.total_entries = self.map.values().map(|v| v.entries.len()).sum();
    }

    fn len(&self) -> usize {
        self.map.len()
    }

    fn total_entries(&self) -> usize {
        self.total_entries
    }
}

/// Independent state machine for one panel of the dual-pane file manager.
pub struct FilePane {
    side: PaneSide,
    limits: PaneLimits,
    location: Option<PaneLocation>,
    open_dir_id: OpenDirId,
    active_request: Option<RequestId>,
    expected_page_seq: u32,
    received_pages: u32,
    next_cursor: Option<PageCursor>,
    status: DirStatus,

    entries: Vec<StoredEntry>,
    sort_buf: String,
    sort_spans: Vec<SortKeySpan>,
    display_overrides: HashMap<usize, String>,
    name_to_entry: HashMap<RawName, usize>,
    mapped_skeletons: HashMap<Vec<u8>, Vec<usize>>,
    sorted_indices: Vec<usize>,
    visible_indices: Vec<usize>,

    sort: SortSpec,
    show_hidden: bool,
    filter_raw: String,
    filter_folded: String,

    selected: BTreeSet<RawName>,
    anchor: Option<RawName>,
    cursor: Option<RawName>,
    pending_cursor_restore: Option<RawName>,
    scroll_offset: usize,

    history: VecDeque<HistoryRecord>,
    cache: BoundedDirCache,

    preview: PreviewState,
    active_preview_request: Option<RequestId>,
}

impl FilePane {
    pub fn new(side: PaneSide, limits: PaneLimits) -> Result<Self, FilesError> {
        limits.validate()?;
        Ok(Self {
            side,
            limits,
            location: None,
            open_dir_id: OpenDirId(0),
            active_request: None,
            expected_page_seq: 0,
            received_pages: 0,
            next_cursor: None,
            status: DirStatus::Unbound,
            entries: Vec::new(),
            sort_buf: String::new(),
            sort_spans: Vec::new(),
            display_overrides: HashMap::new(),
            name_to_entry: HashMap::new(),
            mapped_skeletons: HashMap::new(),
            sorted_indices: Vec::new(),
            visible_indices: Vec::new(),
            sort: SortSpec::default(),
            show_hidden: false,
            filter_raw: String::new(),
            filter_folded: String::new(),
            selected: BTreeSet::new(),
            anchor: None,
            cursor: None,
            pending_cursor_restore: None,
            scroll_offset: 0,
            history: VecDeque::new(),
            cache: BoundedDirCache::new(limits.max_cached_dirs, limits.max_cached_entries_total),
            preview: PreviewState::Idle,
            active_preview_request: None,
        })
    }

    pub const fn side(&self) -> PaneSide {
        self.side
    }

    pub const fn limits(&self) -> PaneLimits {
        self.limits
    }

    pub fn location(&self) -> Option<&PaneLocation> {
        self.location.as_ref()
    }

    pub const fn open_dir_id(&self) -> OpenDirId {
        self.open_dir_id
    }

    pub fn status(&self) -> &DirStatus {
        &self.status
    }

    pub const fn sort_spec(&self) -> SortSpec {
        self.sort
    }

    pub const fn show_hidden(&self) -> bool {
        self.show_hidden
    }

    pub fn filter(&self) -> &str {
        &self.filter_raw
    }

    pub fn total_entries(&self) -> usize {
        self.entries.len()
    }

    pub fn total_visible(&self) -> usize {
        self.visible_indices.len()
    }

    pub fn selected_names(&self) -> &BTreeSet<RawName> {
        &self.selected
    }

    pub fn cursor(&self) -> Option<&RawName> {
        self.cursor.as_ref()
    }

    /// Position of the cursor in the current visible order.
    pub fn cursor_index(&self) -> Option<usize> {
        self.visible_position(self.cursor.as_ref()?)
    }

    /// Requests that the next directory refresh places the cursor on `name` once loaded.
    pub fn set_pending_cursor(&mut self, name: RawName) {
        self.pending_cursor_restore = Some(name);
    }

    /// Removes the current directory from the back-navigation cache so post-mutation
    /// refreshes never serve a stale pre-change snapshot.
    pub fn invalidate_current_cache(&mut self) {
        if let Some(loc) = &self.location {
            let key = CacheKey {
                attempt: loc.attempt,
                project: loc.root.project.clone(),
                root: loc.root.id.clone(),
                path: loc.path.clone(),
            };
            self.cache.remove(&key);
        }
    }

    /// Clears selection without resetting a scheduled `pending_cursor_restore`.
    pub fn clear_selection_keep_pending_cursor(&mut self) {
        self.selected.clear();
        self.anchor = None;
        self.clear_preview();
    }

    /// Picks the surviving neighbor visible entry after removing `removed`,
    /// preferring the entry immediately following the first removed visible row,
    /// or the one immediately preceding it if removing through the end.
    pub fn neighbor_after_removing(&self, removed: &BTreeSet<RawName>) -> Option<RawName> {
        if removed.is_empty() || self.visible_indices.is_empty() {
            return None;
        }
        let first_pos = self
            .visible_indices
            .iter()
            .position(|&idx| removed.contains(&self.entries[idx].entry.name))?;
        for &idx in &self.visible_indices[first_pos..] {
            let name = &self.entries[idx].entry.name;
            if !removed.contains(name) {
                return Some(name.clone());
            }
        }
        for &idx in self.visible_indices[..first_pos].iter().rev() {
            let name = &self.entries[idx].entry.name;
            if !removed.contains(name) {
                return Some(name.clone());
            }
        }
        None
    }

    /// Returns the currently selected names in visible pane order, followed by any
    /// selected names currently hidden by filter/dotfile rules.
    pub fn ordered_selected_names(&self) -> Vec<RawName> {
        if self.selected.is_empty() {
            return Vec::new();
        }
        let mut out = Vec::with_capacity(self.selected.len());
        let mut seen = BTreeSet::new();
        for &idx in &self.visible_indices {
            let name = &self.entries[idx].entry.name;
            if self.selected.contains(name) && seen.insert(name.clone()) {
                out.push(name.clone());
            }
        }
        for name in &self.selected {
            if !seen.contains(name) {
                out.push(name.clone());
            }
        }
        out
    }

    pub fn visible_name(&self, index: usize) -> Option<&RawName> {
        let entry = *self.visible_indices.get(index)?;
        Some(&self.entries[entry].entry.name)
    }

    /// Moves the cursor without touching the selection. Past the end it stops
    /// on the last visible entry.
    pub fn move_cursor(&mut self, index: usize) {
        self.pending_cursor_restore = None;
        let last = self.visible_indices.len().checked_sub(1);
        self.cursor = last
            .and_then(|last| self.visible_name(index.min(last)))
            .cloned();
    }

    pub fn scroll_offset(&self) -> usize {
        self.scroll_offset
    }

    pub fn set_scroll_offset(&mut self, offset: usize) {
        self.scroll_offset = offset;
    }

    pub fn preview(&self) -> &PreviewState {
        &self.preview
    }

    pub fn can_go_up(&self) -> bool {
        self.location
            .as_ref()
            .is_some_and(|loc| !loc.path.is_root())
    }

    pub fn can_go_back(&self) -> bool {
        !self.history.is_empty()
    }

    pub fn cached_dir_count(&self) -> usize {
        self.cache.len()
    }

    pub fn cached_entry_count(&self) -> usize {
        self.cache.total_entries()
    }

    pub fn entry_by_name(&self, name: &RawName) -> Option<&DirEntry> {
        self.name_to_entry
            .get(name)
            .and_then(|&idx| self.entries.get(idx))
            .map(|s| &s.entry)
    }

    /// Directly populates entries in memory (useful for benchmarks and deterministic tests).
    pub fn load_synthetic_entries(&mut self, entries: Vec<DirEntry>) -> Result<(), FilesError> {
        if entries.len() > self.limits.max_entries_per_dir {
            return Err(FilesError::InvalidLimits(
                "synthetic entry count exceeds pane max_entries_per_dir",
            ));
        }
        self.entries.clear();
        self.sort_buf.clear();
        self.sort_spans.clear();
        self.display_overrides.clear();
        self.name_to_entry.clear();
        self.mapped_skeletons.clear();
        self.entries.reserve(entries.len());
        self.sort_spans.reserve(entries.len());
        self.sort_buf.reserve(entries.len().saturating_mul(24));
        self.name_to_entry.reserve(entries.len());
        for entry in entries {
            if !self.name_to_entry.contains_key(&entry.name) {
                let idx = self.entries.len();
                self.name_to_entry.insert(entry.name.clone(), idx);
                let (stored, span, display_override) = StoredEntry::new(entry, &mut self.sort_buf);
                self.entries.push(stored);
                self.sort_spans.push(span);
                if let Some(disp) = display_override {
                    self.display_overrides.insert(idx, disp);
                }
                self.register_entry_ambiguity(idx);
            }
        }
        self.status = if self.entries.is_empty() {
            DirStatus::Empty
        } else {
            DirStatus::Ready
        };
        self.active_request = None;
        self.clear_preview();
        self.rebuild_sorted_and_visible();
        self.prune_selection_and_cursor();
        Ok(())
    }

    pub(crate) fn open_location(
        &mut self,
        location: PaneLocation,
        record_history: bool,
        next_open_dir: OpenDirId,
        next_request: RequestId,
    ) -> PageRequest {
        if record_history {
            self.push_current_to_history();
            self.save_current_to_cache();
        }
        let switching_context = self.location.as_ref().is_none_or(|loc| {
            loc.profile != location.profile
                || loc.attempt != location.attempt
                || loc.root.project != location.root.project
                || loc.root.id != location.root.id
                || loc.labels.host_label != location.labels.host_label
                || loc.labels.user_label != location.labels.user_label
        });
        if let Some(old_loc) = &self.location
            && old_loc.profile == location.profile
            && (old_loc.attempt != location.attempt
                || old_loc.labels.host_label != location.labels.host_label
                || old_loc.labels.user_label != location.labels.user_label)
        {
            self.cache.clear_for_attempt(old_loc.attempt);
        }
        if switching_context {
            self.history.clear();
        }
        self.selected.clear();
        self.anchor = None;
        self.cursor = None;
        self.pending_cursor_restore = None;
        self.scroll_offset = 0;

        self.location = Some(location);
        self.clear_preview();
        self.begin_load(next_open_dir, next_request, false)
    }

    pub(crate) fn enter_dir_with_ids(
        &mut self,
        name: &RawName,
        next_open_dir: OpenDirId,
        next_request: RequestId,
    ) -> Result<PageRequest, FilesError> {
        let loc = self.location.clone().ok_or(FilesError::PaneNotBound)?;
        let entry = self.entry_by_name(name).ok_or(FilesError::EntryNotFound)?;
        match entry.kind {
            EntryKind::Directory => {}
            EntryKind::Symlink { .. } => return Err(FilesError::SymlinkDisplayOnly),
            EntryKind::RegularFile => return Err(FilesError::NotADirectory),
            EntryKind::Unknown => return Err(FilesError::UnsupportedEntryKind),
        }
        let child_path = loc.path.join(name.clone())?;
        self.cursor = Some(name.clone());
        Ok(self.open_location(
            PaneLocation {
                path: child_path,
                ..loc
            },
            true,
            next_open_dir,
            next_request,
        ))
    }

    pub(crate) fn go_up_with_ids(
        &mut self,
        next_open_dir: OpenDirId,
        next_request: RequestId,
    ) -> Result<Option<PageRequest>, FilesError> {
        let loc = self.location.clone().ok_or(FilesError::PaneNotBound)?;
        let Some(parent) = loc.path.parent() else {
            // Upward navigation stops at the configured root.
            return Ok(None);
        };
        let leaving_child = loc.path.file_name().cloned();
        self.push_current_to_history();
        self.save_current_to_cache();
        self.selected.clear();
        self.anchor = None;
        self.cursor = None;
        self.pending_cursor_restore = leaving_child;
        self.scroll_offset = 0;
        self.location = Some(PaneLocation {
            path: parent,
            ..loc
        });
        self.clear_preview();
        Ok(Some(self.begin_load(next_open_dir, next_request, false)))
    }

    pub(crate) fn go_back_with_ids(
        &mut self,
        next_open_dir: OpenDirId,
        next_request: RequestId,
    ) -> BackOutcome {
        let Some(prev) = self.history.pop_back() else {
            return BackOutcome::AtStart;
        };
        self.save_current_to_cache();
        self.clear_preview();
        self.selected.clear();
        self.anchor = None;
        self.cursor = prev.cursor.clone();
        self.pending_cursor_restore = prev.cursor.clone();
        self.scroll_offset = prev.scroll_offset;

        let current_attempt = self
            .location
            .as_ref()
            .filter(|loc| loc.profile == prev.attempt.profile())
            .map(|loc| loc.attempt)
            .unwrap_or(prev.attempt);

        self.location = Some(PaneLocation {
            profile: current_attempt.profile(),
            attempt: current_attempt,
            root: prev.root.clone(),
            path: prev.path.clone(),
            labels: prev.labels,
        });

        let cache_key = CacheKey {
            attempt: current_attempt,
            project: prev.root.project,
            root: prev.root.id,
            path: prev.path,
        };
        if let Some(cached) = self.cache.get(&cache_key) {
            let cloned = cached.entries.clone();
            let cloned_buf = cached.sort_buf.clone();
            let cloned_spans = cached.sort_spans.clone();
            let cloned_overrides = cached.display_overrides.clone();
            self.open_dir_id = next_open_dir;
            self.active_request = None;
            self.expected_page_seq = 0;
            self.received_pages = 0;
            self.next_cursor = None;
            self.entries = cloned;
            self.sort_buf = cloned_buf;
            self.sort_spans = cloned_spans;
            self.display_overrides = cloned_overrides;
            self.name_to_entry.clear();
            self.mapped_skeletons.clear();
            for (idx, item) in self.entries.iter().enumerate() {
                self.name_to_entry.insert(item.entry.name.clone(), idx);
            }
            self.status = if self.entries.is_empty() {
                DirStatus::Empty
            } else {
                DirStatus::Ready
            };
            self.rebuild_sorted_and_visible();
            self.prune_selection_and_cursor();
            BackOutcome::RestoredFromCache {
                scroll_offset: self.scroll_offset,
            }
        } else {
            let request = self.begin_load(next_open_dir, next_request, false);
            BackOutcome::ReloadRequired {
                request,
                scroll_offset: self.scroll_offset,
            }
        }
    }

    pub(crate) fn refresh_with_ids(
        &mut self,
        next_open_dir: OpenDirId,
        next_request: RequestId,
    ) -> Result<PageRequest, FilesError> {
        if self.location.is_none() {
            return Err(FilesError::PaneNotBound);
        }
        self.clear_preview();
        Ok(self.begin_load(next_open_dir, next_request, true))
    }

    pub(crate) fn request_next_page_with_id(
        &mut self,
        next_request: RequestId,
    ) -> Result<Option<PageRequest>, FilesError> {
        let loc = self.location.as_ref().ok_or(FilesError::PaneNotBound)?;
        let has_more = matches!(self.status, DirStatus::Partial { has_more: true, .. });
        if !has_more || self.active_request.is_some() {
            return Ok(None);
        }
        self.active_request = Some(next_request);
        Ok(Some(PageRequest {
            request_id: next_request,
            open_dir_id: self.open_dir_id,
            attempt: loc.attempt,
            project: loc.root.project.clone(),
            root: loc.root.id.clone(),
            path: loc.path.clone(),
            page_index: self.expected_page_seq,
            cursor: self.next_cursor.clone(),
            page_size: self.limits.page_size,
        }))
    }

    /// Applies one paginated directory-listing response with strict gating by
    /// attempt, open directory ID, request ID, and sequential page index.
    pub fn apply_page(&mut self, response: PageResponse) -> ApplyPageOutcome {
        let Some(loc) = &self.location else {
            return ApplyPageOutcome::IgnoredStaleDir;
        };
        if response.attempt != loc.attempt {
            return ApplyPageOutcome::IgnoredStaleAttempt;
        }
        if response.open_dir_id != self.open_dir_id {
            return ApplyPageOutcome::IgnoredStaleDir;
        }
        if self.active_request != Some(response.request_id) {
            // Also detect a replay of an already received page on the same open_dir_id.
            if response.page_index < self.expected_page_seq {
                return ApplyPageOutcome::IgnoredDuplicatePage;
            }
            return ApplyPageOutcome::IgnoredStaleRequest;
        }

        if response.page_index < self.expected_page_seq {
            return ApplyPageOutcome::IgnoredDuplicatePage;
        }
        if response.page_index > self.expected_page_seq {
            self.active_request = None;
            self.status = DirStatus::Error {
                kind: DirErrorKind::SequenceGap,
                message: format!(
                    "expected page {}, received {}",
                    self.expected_page_seq, response.page_index
                ),
            };
            return ApplyPageOutcome::SequenceGap {
                expected: self.expected_page_seq,
                received: response.page_index,
            };
        }

        self.active_request = None;
        match response.payload {
            PagePayload::Page {
                entries,
                has_more,
                next_cursor,
                total_hint,
            } => {
                let start_idx = self.entries.len();
                self.entries.reserve(entries.len());
                self.sort_spans.reserve(entries.len());
                self.sort_buf.reserve(entries.len().saturating_mul(24));
                self.name_to_entry.reserve(entries.len());
                for entry in entries {
                    if self.name_to_entry.contains_key(&entry.name) {
                        continue;
                    }
                    if self.entries.len() >= self.limits.max_entries_per_dir {
                        self.status = DirStatus::Error {
                            kind: DirErrorKind::EntryLimitExceeded,
                            message: format!(
                                "directory exceeded entry limit {}",
                                self.limits.max_entries_per_dir
                            ),
                        };
                        self.merge_new_entries(start_idx);
                        self.prune_selection_and_cursor();
                        return ApplyPageOutcome::EntryLimitExceeded {
                            max: self.limits.max_entries_per_dir,
                        };
                    }
                    let idx = self.entries.len();
                    self.name_to_entry.insert(entry.name.clone(), idx);
                    let (stored, span, display_override) =
                        StoredEntry::new(entry, &mut self.sort_buf);
                    self.entries.push(stored);
                    self.sort_spans.push(span);
                    if let Some(disp) = display_override {
                        self.display_overrides.insert(idx, disp);
                    }
                    self.register_entry_ambiguity(idx);
                }

                self.expected_page_seq += 1;
                self.received_pages += 1;
                self.next_cursor = next_cursor;

                self.merge_new_entries(start_idx);
                if let Some(pending) = self.pending_cursor_restore.as_ref()
                    && self.name_to_entry.contains_key(pending)
                {
                    self.cursor = self.pending_cursor_restore.take();
                }

                if has_more {
                    self.status = DirStatus::Partial {
                        received_pages: self.received_pages,
                        received_entries: self.entries.len(),
                        total_hint,
                        has_more: true,
                    };
                } else {
                    self.prune_selection_and_cursor();
                    self.status = if self.entries.is_empty() {
                        DirStatus::Empty
                    } else {
                        DirStatus::Ready
                    };
                    self.save_current_to_cache();
                }
                ApplyPageOutcome::Applied
            }
            PagePayload::PermissionDenied { message } => {
                self.entries.clear();
                self.sort_buf.clear();
                self.sort_spans.clear();
                self.display_overrides.clear();
                self.name_to_entry.clear();
                self.mapped_skeletons.clear();
                self.sorted_indices.clear();
                self.visible_indices.clear();
                self.selected.clear();
                self.anchor = None;
                self.cursor = None;
                self.pending_cursor_restore = None;
                self.clear_preview();
                self.status = DirStatus::PermissionDenied {
                    message: sanitize_label(&message, 160),
                };
                ApplyPageOutcome::Applied
            }
            PagePayload::Error { kind, message } => {
                self.status = DirStatus::Error {
                    kind,
                    message: sanitize_label(&message, 160),
                };
                ApplyPageOutcome::Applied
            }
        }
    }

    /// Marks the pane stale if it belongs to the disconnected attempt.
    ///
    /// Cached rows remain visible for read-only inspection while in-flight
    /// listing and preview requests are cancelled.
    pub fn on_attempt_lost(&mut self, attempt: AttemptId) {
        if self
            .location
            .as_ref()
            .is_some_and(|loc| loc.attempt == attempt)
        {
            let previous_was_complete = matches!(self.status, DirStatus::Ready | DirStatus::Empty);
            self.active_request = None;
            self.cancel_pending_preview();
            self.status = DirStatus::Stale {
                reason: StaleReason::ConnectionLost,
                previous_was_complete,
            };
        }
        self.cache.clear_for_attempt(attempt);
    }

    /// Rebinds a pane on the same server profile to a fresh reconnect attempt
    /// and starts a clean listing reload (rejecting any late packets from the old attempt).
    pub(crate) fn rebind_attempt_with_ids(
        &mut self,
        new_attempt: AttemptId,
        next_open_dir: OpenDirId,
        next_request: RequestId,
    ) -> Result<Option<PageRequest>, FilesError> {
        let Some(loc) = self.location.as_mut() else {
            return Ok(None);
        };
        if loc.profile != new_attempt.profile() {
            return Err(FilesError::AttemptProfileMismatch {
                expected: loc.profile,
                actual: new_attempt.profile(),
            });
        }
        let old_attempt = loc.attempt;
        if old_attempt == new_attempt {
            return Ok(None);
        }
        loc.attempt = new_attempt;
        self.cache.clear_for_attempt(old_attempt);
        self.clear_preview();
        Ok(Some(self.begin_load(next_open_dir, next_request, true)))
    }

    /// Changes sort order without copying directory entries and preserves selection by raw name.
    pub fn set_sort(&mut self, spec: SortSpec) {
        if self.sort == spec {
            return;
        }
        self.sort = spec;
        self.rebuild_sorted_and_visible();
    }

    /// Toggles visibility of dot-prefixed hidden entries without re-sorting.
    pub fn set_show_hidden(&mut self, show: bool) {
        if self.show_hidden == show {
            return;
        }
        self.show_hidden = show;
        self.rebuild_visible_from_sorted();
    }

    /// Updates case-insensitive substring filter without re-sorting.
    ///
    /// When the new folded filter narrows the previous filter (e.g. letter-by-letter typing),
    /// filters only the current visible slice in place while preserving sorted order.
    pub fn set_filter(&mut self, filter: &str) {
        let clamped: String = filter.chars().take(self.limits.max_filter_chars).collect();
        if self.filter_raw == clamped {
            return;
        }
        let new_folded = clamped.to_lowercase();
        let folded_unchanged = new_folded == self.filter_folded;
        let can_narrow = !new_folded.is_empty() && new_folded.contains(self.filter_folded.as_str());
        self.filter_raw = clamped;
        self.filter_folded = new_folded;
        if folded_unchanged {
            return;
        }
        if can_narrow {
            let needle = self.filter_folded.as_str();
            let spans = &self.sort_spans;
            let buf = self.sort_buf.as_str();
            if needle.len() == 1 {
                let b = needle.as_bytes()[0];
                self.visible_indices
                    .retain(|&idx| spans[idx].key(buf).as_bytes().contains(&b));
            } else {
                self.visible_indices
                    .retain(|&idx| spans[idx].key(buf).contains(needle));
            }
        } else {
            self.rebuild_visible_from_sorted();
        }
    }

    /// Selects a single entry by exact raw name and clears any stale preview.
    pub fn select_single(&mut self, name: &RawName) -> Result<(), FilesError> {
        if !self.name_to_entry.contains_key(name) {
            return Err(FilesError::EntryNotFound);
        }
        let changed = self.cursor.as_ref() != Some(name);
        self.pending_cursor_restore = None;
        self.selected.clear();
        self.selected.insert(name.clone());
        self.anchor = Some(name.clone());
        self.cursor = Some(name.clone());
        if changed {
            let same_ready_preview = matches!(
                &self.preview,
                PreviewState::Ready(p) if p.target.file_name() == Some(name)
            );
            if !same_ready_preview {
                self.clear_preview();
            }
        }
        Ok(())
    }

    /// Toggles one entry in the multi-selection set without clearing other selections.
    pub fn toggle_select(&mut self, name: &RawName) -> Result<bool, FilesError> {
        if !self.name_to_entry.contains_key(name) {
            return Err(FilesError::EntryNotFound);
        }
        self.pending_cursor_restore = None;
        let now_selected = if self.selected.contains(name) {
            self.selected.remove(name);
            false
        } else {
            self.selected.insert(name.clone());
            true
        };
        self.anchor = Some(name.clone());
        self.cursor = Some(name.clone());
        self.clear_preview();
        Ok(now_selected)
    }

    /// Selects a contiguous range in the current visible order from the anchor to `target`.
    pub fn select_range_to(&mut self, target: &RawName) -> Result<usize, FilesError> {
        let target_pos = self
            .visible_position(target)
            .ok_or(FilesError::EntryNotFound)?;
        let anchor_pos = match self.anchor.as_ref().and_then(|a| self.visible_position(a)) {
            Some(pos) => pos,
            None => {
                self.anchor = Some(target.clone());
                target_pos
            }
        };
        let (start, end) = if anchor_pos <= target_pos {
            (anchor_pos, target_pos)
        } else {
            (target_pos, anchor_pos)
        };
        self.pending_cursor_restore = None;
        self.selected.clear();
        for &entry_idx in &self.visible_indices[start..=end] {
            self.selected
                .insert(self.entries[entry_idx].entry.name.clone());
        }
        self.cursor = Some(target.clone());
        self.clear_preview();
        Ok(self.selected.len())
    }

    pub fn select_all_visible(&mut self) -> usize {
        self.selected.clear();
        for &entry_idx in &self.visible_indices {
            self.selected
                .insert(self.entries[entry_idx].entry.name.clone());
        }
        self.selected.len()
    }

    pub fn clear_selection(&mut self) {
        self.pending_cursor_restore = None;
        self.selected.clear();
        self.anchor = None;
        self.clear_preview();
    }

    pub(crate) fn request_preview_with_id(
        &mut self,
        name: &RawName,
        next_request: RequestId,
    ) -> Result<PreviewRequest, FilesError> {
        let loc = self.location.as_ref().ok_or(FilesError::PaneNotBound)?;
        let entry = self.entry_by_name(name).ok_or(FilesError::EntryNotFound)?;
        match entry.kind {
            EntryKind::RegularFile => {}
            EntryKind::Directory => {
                self.clear_preview();
                return Err(FilesError::UnsupportedEntryKind);
            }
            EntryKind::Symlink { .. } => {
                self.clear_preview();
                return Err(FilesError::SymlinkDisplayOnly);
            }
            EntryKind::Unknown => {
                self.clear_preview();
                return Err(FilesError::UnsupportedEntryKind);
            }
        }
        let target = loc.path.join(name.clone())?;
        self.active_preview_request = Some(next_request);
        self.preview = PreviewState::Loading {
            request_id: next_request,
            target: target.clone(),
        };
        Ok(PreviewRequest {
            request_id: next_request,
            attempt: loc.attempt,
            project: loc.root.project.clone(),
            root: loc.root.id.clone(),
            path: target,
            max_bytes: self.limits.preview.max_bytes,
        })
    }

    /// Applies a bounded preview response, discarding responses from old attempts,
    /// superseded selections, or mismatched target paths.
    pub fn apply_preview(&mut self, response: PreviewResponse) -> ApplyPreviewOutcome {
        let Some(loc) = &self.location else {
            return ApplyPreviewOutcome::IgnoredStaleRequest;
        };
        if response.attempt != loc.attempt {
            return ApplyPreviewOutcome::IgnoredStaleAttempt;
        }
        if self.active_preview_request != Some(response.request_id) {
            return ApplyPreviewOutcome::IgnoredStaleRequest;
        }
        let target_matches = matches!(
            &self.preview,
            PreviewState::Loading { request_id, target }
                if *request_id == response.request_id && *target == response.path
        );
        if !target_matches {
            return ApplyPreviewOutcome::IgnoredStaleRequest;
        }
        self.active_preview_request = None;
        match response.payload {
            PreviewPayload::Data {
                bytes,
                total_size,
                truncated_by_source,
            } => {
                let preview = FilePreview::from_bytes(
                    response.path,
                    &bytes,
                    total_size,
                    truncated_by_source,
                    self.limits.preview,
                );
                self.preview = PreviewState::Ready(preview);
            }
            PreviewPayload::Error { kind, message } => {
                self.preview = PreviewState::Error {
                    target: response.path,
                    kind,
                    message: sanitize_label(&message, 160),
                };
            }
        }
        ApplyPreviewOutcome::Applied
    }

    /// Returns only the requested visible slice in O(limit) without copying the full catalog
    /// or recomputing display text and visual ambiguity on every frame.
    pub fn window(&self, offset: usize, limit: usize) -> PaneWindow {
        let total_visible = self.visible_indices.len();
        if limit == 0 || offset >= total_visible {
            return PaneWindow {
                offset,
                total_entries: self.entries.len(),
                total_visible,
                rows: Vec::new(),
            };
        }
        let end = offset.saturating_add(limit).min(total_visible);
        let slice = &self.visible_indices[offset..end];
        let has_selection = !self.selected.is_empty();

        let has_overrides = !self.display_overrides.is_empty();
        let buf = self.sort_buf.as_str();
        let mut rows = Vec::with_capacity(slice.len());
        for (rel_i, &entry_idx) in slice.iter().enumerate() {
            let stored = &self.entries[entry_idx];
            let span = self.sort_spans[entry_idx];
            let is_ambiguous = span.is_ambiguous();
            let display_name = if has_overrides {
                self.display_overrides
                    .get(&entry_idx)
                    .map(String::as_str)
                    .unwrap_or_else(|| span.key(buf))
                    .to_owned()
            } else {
                span.key(buf).to_owned()
            };
            rows.push(VisibleRow {
                visible_index: offset + rel_i,
                raw_name: stored.entry.name.clone(),
                display_name,
                visually_ambiguous: is_ambiguous,
                disambiguation_tag: is_ambiguous.then(|| stored.entry.name.raw_byte_tag()),
                has_invalid_utf8: !span.is_valid_utf8(),
                has_control_chars: span.has_control_chars(),
                kind: stored.entry.kind.clone(),
                size: stored.entry.size,
                modified_unix_secs: stored.entry.modified_unix_secs,
                is_hidden: span.is_hidden(),
                selected: has_selection && self.selected.contains(&stored.entry.name),
                is_cursor: self.cursor.as_ref() == Some(&stored.entry.name),
            });
        }

        PaneWindow {
            offset,
            total_entries: self.entries.len(),
            total_visible,
            rows,
        }
    }

    fn cancel_pending_preview(&mut self) {
        self.active_preview_request = None;
        if matches!(self.preview, PreviewState::Loading { .. }) {
            self.preview = PreviewState::Idle;
        }
    }

    fn clear_preview(&mut self) {
        self.active_preview_request = None;
        self.preview = PreviewState::Idle;
    }

    fn display_str(&self, idx: usize) -> &str {
        self.display_overrides
            .get(&idx)
            .map(String::as_str)
            .unwrap_or_else(|| self.sort_spans[idx].key(&self.sort_buf))
    }

    fn register_entry_ambiguity(&mut self, idx: usize) {
        if self.sort_spans[idx].is_plain_skeleton() {
            if !self.mapped_skeletons.is_empty()
                && let Some(twins) = self
                    .mapped_skeletons
                    .get(self.entries[idx].entry.name.as_bytes())
            {
                self.sort_spans[idx].mark_ambiguous();
                for &twin_idx in twins {
                    self.sort_spans[twin_idx].mark_ambiguous();
                }
            }
            return;
        }

        let skel_bytes = RawName::visual_skeleton_from_display(self.display_str(idx)).into_bytes();
        if let Ok(skel_name) = RawName::from_bytes(skel_bytes.clone())
            && let Some(&plain_idx) = self.name_to_entry.get(&skel_name)
            && plain_idx != idx
            && self.sort_spans[plain_idx].is_plain_skeleton()
        {
            self.sort_spans[plain_idx].mark_ambiguous();
            self.sort_spans[idx].mark_ambiguous();
        }

        let bucket = self.mapped_skeletons.entry(skel_bytes).or_default();
        bucket.push(idx);
        if bucket.len() == 2 {
            let first = bucket[0];
            self.sort_spans[first].mark_ambiguous();
            self.sort_spans[idx].mark_ambiguous();
        } else if bucket.len() > 2 {
            self.sort_spans[idx].mark_ambiguous();
        }
    }

    fn begin_load(
        &mut self,
        next_open_dir: OpenDirId,
        next_request: RequestId,
        preserve_selection: bool,
    ) -> PageRequest {
        self.open_dir_id = next_open_dir;
        self.active_request = Some(next_request);
        self.expected_page_seq = 0;
        self.received_pages = 0;
        self.next_cursor = None;
        self.entries.clear();
        self.sort_buf.clear();
        self.sort_spans.clear();
        self.display_overrides.clear();
        self.name_to_entry.clear();
        self.mapped_skeletons.clear();
        self.sorted_indices.clear();
        self.visible_indices.clear();
        if !preserve_selection {
            self.selected.clear();
            self.anchor = None;
        }
        self.status = DirStatus::Loading {
            received_pages: 0,
            received_entries: 0,
        };
        let loc = self
            .location
            .as_ref()
            .expect("begin_load called without bound location");
        PageRequest {
            request_id: next_request,
            open_dir_id: self.open_dir_id,
            attempt: loc.attempt,
            project: loc.root.project.clone(),
            root: loc.root.id.clone(),
            path: loc.path.clone(),
            page_index: 0,
            cursor: None,
            page_size: self.limits.page_size,
        }
    }

    fn push_current_to_history(&mut self) {
        let Some(loc) = &self.location else {
            return;
        };
        if self.history.len() >= self.limits.max_history {
            self.history.pop_front();
        }
        self.history.push_back(HistoryRecord {
            attempt: loc.attempt,
            root: loc.root.clone(),
            labels: loc.labels.clone(),
            path: loc.path.clone(),
            cursor: self.cursor.clone(),
            scroll_offset: self.scroll_offset,
        });
    }

    fn save_current_to_cache(&mut self) {
        if !matches!(self.status, DirStatus::Ready | DirStatus::Empty) {
            return;
        }
        if !self.cache.can_fit(self.entries.len()) {
            return;
        }
        let Some(loc) = &self.location else {
            return;
        };
        let key = CacheKey {
            attempt: loc.attempt,
            project: loc.root.project.clone(),
            root: loc.root.id.clone(),
            path: loc.path.clone(),
        };
        self.cache.insert(
            key,
            self.entries.clone(),
            self.sort_buf.clone(),
            self.sort_spans.clone(),
            self.display_overrides.clone(),
        );
    }

    pub fn visible_position(&self, name: &RawName) -> Option<usize> {
        let &target_idx = self.name_to_entry.get(name)?;
        self.visible_indices
            .iter()
            .position(|&idx| idx == target_idx)
    }

    /// Merges newly appended entries `start_idx..self.entries.len()` into `sorted_indices`
    /// and `visible_indices` without re-sorting previously sorted pages.
    fn merge_new_entries(&mut self, start_idx: usize) {
        let end_idx = self.entries.len();
        if start_idx >= end_idx {
            return;
        }
        let sort = self.sort;
        let show_hidden = self.show_hidden;
        let filter = self.filter_folded.as_str();
        let has_filter = !filter.is_empty();
        let entries = &self.entries;
        let spans = &self.sort_spans;
        let buf = self.sort_buf.as_str();

        let mut batch: Vec<usize> = (start_idx..end_idx).collect();
        batch.sort_unstable_by(|&a, &b| compare_index(a, b, entries, spans, buf, sort));

        let batch_visible: Vec<usize> = batch
            .iter()
            .copied()
            .filter(|&idx| {
                let span = spans[idx];
                (show_hidden || !span.is_hidden())
                    && (!has_filter || span.key(buf).contains(filter))
            })
            .collect();

        if self.sorted_indices.is_empty() {
            self.sorted_indices = batch;
            self.visible_indices = batch_visible;
            return;
        }

        let last_old = *self.sorted_indices.last().unwrap();
        let first_new = batch[0];
        if compare_index(last_old, first_new, entries, spans, buf, sort) != Ordering::Greater {
            self.sorted_indices.extend_from_slice(&batch);
            self.visible_indices.extend_from_slice(&batch_visible);
            return;
        }

        self.sorted_indices =
            merge_sorted_indices(&self.sorted_indices, &batch, entries, spans, buf, sort);
        if !batch_visible.is_empty() {
            if self.visible_indices.is_empty() {
                self.visible_indices = batch_visible;
            } else {
                self.visible_indices = merge_sorted_indices(
                    &self.visible_indices,
                    &batch_visible,
                    entries,
                    spans,
                    buf,
                    sort,
                );
            }
        }
    }

    fn rebuild_sorted_and_visible(&mut self) {
        let len = self.entries.len();
        self.sorted_indices.clear();
        self.sorted_indices.extend(0..len);
        let entries = &self.entries;
        let spans = &self.sort_spans;
        let buf = self.sort_buf.as_str();
        let sort = self.sort;
        self.sorted_indices
            .sort_unstable_by(|&a, &b| compare_index(a, b, entries, spans, buf, sort));
        self.rebuild_visible_from_sorted();
    }

    fn rebuild_visible_from_sorted(&mut self) {
        self.visible_indices.clear();
        let show_hidden = self.show_hidden;
        let filter = self.filter_folded.as_str();
        let has_filter = !filter.is_empty();
        if !has_filter && show_hidden {
            self.visible_indices.extend_from_slice(&self.sorted_indices);
            return;
        }
        let spans = &self.sort_spans;
        let buf = self.sort_buf.as_str();
        if !has_filter {
            for &idx in &self.sorted_indices {
                if !spans[idx].is_hidden() {
                    self.visible_indices.push(idx);
                }
            }
            return;
        }
        if show_hidden {
            for &idx in &self.sorted_indices {
                if spans[idx].key(buf).contains(filter) {
                    self.visible_indices.push(idx);
                }
            }
        } else {
            for &idx in &self.sorted_indices {
                let span = spans[idx];
                if !span.is_hidden() && span.key(buf).contains(filter) {
                    self.visible_indices.push(idx);
                }
            }
        }
    }

    fn prune_selection_and_cursor(&mut self) {
        self.selected
            .retain(|name| self.name_to_entry.contains_key(name));
        if let Some(anchor) = &self.anchor
            && !self.name_to_entry.contains_key(anchor)
        {
            self.anchor = None;
        }
        if let Some(pending) = self.pending_cursor_restore.take() {
            if self.name_to_entry.contains_key(&pending) {
                self.cursor = Some(pending);
            } else if let Some(cur) = &self.cursor
                && !self.name_to_entry.contains_key(cur)
            {
                self.cursor = None;
            }
        } else if let Some(cur) = &self.cursor
            && !self.name_to_entry.contains_key(cur)
        {
            self.cursor = None;
        }
    }
}

impl fmt::Debug for FilePane {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("FilePane")
            .field("side", &self.side)
            .field("open_dir_id", &self.open_dir_id)
            .field("status", &self.status)
            .field("total_entries", &self.entries.len())
            .field("total_visible", &self.visible_indices.len())
            .field("selected_count", &self.selected.len())
            .finish()
    }
}

/// Dual-pane file manager coordinating two independent panels with globally unique IDs.
pub struct DualPaneManager {
    left: FilePane,
    right: FilePane,
    active: PaneSide,
    next_open_dir_id: u64,
    next_request_id: u64,
}

impl DualPaneManager {
    pub fn new(limits: PaneLimits) -> Result<Self, FilesError> {
        Ok(Self {
            left: FilePane::new(PaneSide::Left, limits)?,
            right: FilePane::new(PaneSide::Right, limits)?,
            active: PaneSide::Left,
            next_open_dir_id: 1,
            next_request_id: 1,
        })
    }

    pub const fn active_side(&self) -> PaneSide {
        self.active
    }

    pub fn set_active(&mut self, side: PaneSide) {
        self.active = side;
    }

    pub fn pane(&self, side: PaneSide) -> &FilePane {
        match side {
            PaneSide::Left => &self.left,
            PaneSide::Right => &self.right,
        }
    }

    pub fn pane_mut(&mut self, side: PaneSide) -> &mut FilePane {
        match side {
            PaneSide::Left => &mut self.left,
            PaneSide::Right => &mut self.right,
        }
    }

    pub fn open_root(
        &mut self,
        side: PaneSide,
        attempt: AttemptId,
        root: ProjectRoot,
        labels: EndpointLabels,
        path: RelPath,
    ) -> PageRequest {
        let open_dir = self.alloc_open_dir();
        let req = self.alloc_request();
        self.pane_mut(side).open_location(
            PaneLocation {
                profile: attempt.profile(),
                attempt,
                root,
                path,
                labels,
            },
            false,
            open_dir,
            req,
        )
    }

    pub fn enter_dir(&mut self, side: PaneSide, name: &RawName) -> Result<PageRequest, FilesError> {
        let open_dir = self.alloc_open_dir();
        let req = self.alloc_request();
        self.pane_mut(side).enter_dir_with_ids(name, open_dir, req)
    }

    pub fn go_up(&mut self, side: PaneSide) -> Result<Option<PageRequest>, FilesError> {
        let open_dir = self.alloc_open_dir();
        let req = self.alloc_request();
        self.pane_mut(side).go_up_with_ids(open_dir, req)
    }

    pub fn go_back(&mut self, side: PaneSide) -> BackOutcome {
        let open_dir = self.alloc_open_dir();
        let req = self.alloc_request();
        self.pane_mut(side).go_back_with_ids(open_dir, req)
    }

    pub fn refresh(&mut self, side: PaneSide) -> Result<PageRequest, FilesError> {
        let open_dir = self.alloc_open_dir();
        let req = self.alloc_request();
        self.pane_mut(side).refresh_with_ids(open_dir, req)
    }

    pub fn request_next_page(&mut self, side: PaneSide) -> Result<Option<PageRequest>, FilesError> {
        let req = self.alloc_request();
        self.pane_mut(side).request_next_page_with_id(req)
    }

    pub fn request_preview(
        &mut self,
        side: PaneSide,
        name: &RawName,
    ) -> Result<PreviewRequest, FilesError> {
        let req = self.alloc_request();
        self.pane_mut(side).request_preview_with_id(name, req)
    }

    pub fn apply_page(&mut self, side: PaneSide, response: PageResponse) -> ApplyPageOutcome {
        self.pane_mut(side).apply_page(response)
    }

    pub fn apply_preview(
        &mut self,
        side: PaneSide,
        response: PreviewResponse,
    ) -> ApplyPreviewOutcome {
        self.pane_mut(side).apply_preview(response)
    }

    /// Propagates connection loss only to panes bound to `attempt`.
    pub fn on_attempt_lost(&mut self, attempt: AttemptId) {
        self.left.on_attempt_lost(attempt);
        self.right.on_attempt_lost(attempt);
    }

    /// Rebinds a pane to a fresh reconnect attempt on the same profile.
    pub fn rebind_attempt(
        &mut self,
        side: PaneSide,
        new_attempt: AttemptId,
    ) -> Result<Option<PageRequest>, FilesError> {
        let open_dir = self.alloc_open_dir();
        let req = self.alloc_request();
        self.pane_mut(side)
            .rebind_attempt_with_ids(new_attempt, open_dir, req)
    }

    fn alloc_open_dir(&mut self) -> OpenDirId {
        let id = OpenDirId(self.next_open_dir_id);
        self.next_open_dir_id += 1;
        id
    }

    fn alloc_request(&mut self) -> RequestId {
        let id = RequestId(self.next_request_id);
        self.next_request_id += 1;
        id
    }
}

impl fmt::Debug for DualPaneManager {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("DualPaneManager")
            .field("active", &self.active)
            .field("left", &self.left)
            .field("right", &self.right)
            .finish()
    }
}

fn compare_index(
    a_idx: usize,
    b_idx: usize,
    entries: &[StoredEntry],
    spans: &[SortKeySpan],
    sort_buf: &str,
    spec: SortSpec,
) -> Ordering {
    let a = &entries[a_idx];
    let b = &entries[b_idx];
    if spec.dirs_first {
        let dir_ord = b.entry.kind.is_dir().cmp(&a.entry.kind.is_dir());
        if dir_ord != Ordering::Equal {
            return dir_ord;
        }
    }

    let primary = match spec.field {
        SortField::Name => apply_order(
            spans[a_idx].key(sort_buf).cmp(spans[b_idx].key(sort_buf)),
            spec.order,
        ),
        SortField::Size => compare_optional(a.entry.size, b.entry.size, spec.order),
        SortField::Modified => {
            let ta = a
                .entry
                .modified_unix_secs
                .map(|s| (s, a.entry.modified_nanos.unwrap_or(0)));
            let tb = b
                .entry
                .modified_unix_secs
                .map(|s| (s, b.entry.modified_nanos.unwrap_or(0)));
            compare_optional(ta, tb, spec.order)
        }
    };
    if primary != Ordering::Equal {
        return primary;
    }

    // Total deterministic tie-breakers.
    spans[a_idx]
        .key(sort_buf)
        .cmp(spans[b_idx].key(sort_buf))
        .then_with(|| a.entry.name.as_bytes().cmp(b.entry.name.as_bytes()))
}

fn merge_sorted_indices(
    old: &[usize],
    batch: &[usize],
    entries: &[StoredEntry],
    spans: &[SortKeySpan],
    sort_buf: &str,
    sort: SortSpec,
) -> Vec<usize> {
    let mut out = Vec::with_capacity(old.len() + batch.len());
    let mut pos = 0usize;
    for &b in batch {
        if pos >= old.len() {
            out.push(b);
            continue;
        }
        let mut lo = pos;
        let mut step = 1usize;
        let mut hi = lo;
        while hi < old.len()
            && compare_index(old[hi], b, entries, spans, sort_buf, sort) != Ordering::Greater
        {
            lo = hi + 1;
            hi = lo.saturating_add(step).min(old.len());
            step = step.saturating_mul(2);
        }
        let rel = old[lo..hi].partition_point(|&o| {
            compare_index(o, b, entries, spans, sort_buf, sort) != Ordering::Greater
        });
        let split = lo + rel;
        out.extend_from_slice(&old[pos..split]);
        out.push(b);
        pos = split;
    }
    out.extend_from_slice(&old[pos..]);
    out
}

/// Known values (`Some`) always sort ahead of unknown (`None`) so `Some(0)` is
/// never confused with missing metadata in either ascending or descending order.
fn compare_optional<T: Ord>(a: Option<T>, b: Option<T>, order: SortOrder) -> Ordering {
    match (a, b) {
        (Some(x), Some(y)) => apply_order(x.cmp(&y), order),
        (Some(_), None) => Ordering::Less,
        (None, Some(_)) => Ordering::Greater,
        (None, None) => Ordering::Equal,
    }
}

fn apply_order(ord: Ordering, order: SortOrder) -> Ordering {
    match order {
        SortOrder::Ascending => ord,
        SortOrder::Descending => ord.reverse(),
    }
}
