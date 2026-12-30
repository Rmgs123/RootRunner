#![forbid(unsafe_code)]

//! Pure in-memory state machine for RootRunner's dual-pane file manager and
//! virtual flash-drive (carrier) cross-server transfer workflow.
//!
//! # Architectural Boundaries
//!
//! This crate owns state, path validation, conflict planning, transfer queues,
//! and separated UI views. It performs **no** SSH/SFTP I/O, touches **no** local
//! filesystem or OS clipboard, never deletes source files, never builds shell
//! command strings, and never implements custom integrity hash algorithms:
//!
//! 1. **Identities & Ubuntu Paths** ([`ids`], [`path`]): separates profile,
//!    attempt, project, configured root, open directory, request, and operation
//!    IDs; stores lossless raw filename bytes ([`RawName`]) separately from
//!    escaped display text. Lexical path checks never replace server-side
//!    permission and canonical-target checks in CORE's SFTP adapter.
//! 2. **Dual-Pane Browser & Preview** ([`browser`], [`preview`]): two independent
//!    panels ([`DualPaneManager`]) with paginated listing, attempt/directory/page
//!    gating, stable sorting, O(N) filtering without re-sorting, O(window) row
//!    slicing, bounded history/cache, and bounded text/binary preview.
//! 3. **Virtual Carrier, Planning & Transfer Queue** ([`carrier`], [`plan`],
//!    [`transfer`]): private reference-only flash drive ([`VirtualCarrier`]),
//!    explicit conflict resolution without default overwrites ([`TransferPlan`]),
//!    and a bounded staged transfer queue ([`TransferQueue`]) exchanging typed
//!    [`AdapterCommand`]s and [`AdapterEvent`]s with CORE's future adapter.
//! 4. **Separated Views** ([`views`]): private local views ([`PaneView`],
//!    [`PersonalCarrierView`], [`PersonalTransferView`]) separated from
//!    zero-string shared-world representations ([`PublicCarrierView`],
//!    [`RoomTransferView`], [`TransferDiagnostic`]).
//!
//! ```
//! use rootrunner_files::{
//!     CarrierId, CarrierLimits, ContentDigest, DestinationContext, DualPaneManager,
//!     EndpointLabels, MemoryCluster, PaneLimits, PaneSide, ProfileId, ProjectId, ProjectRoot,
//!     RawName, RelPath, RootId, TransferId, TransferLimits, TransferPlan, TransferQueue,
//!     VirtualCarrier,
//! };
//! use sha2::{Digest as _, Sha256};
//!
//! fn sha256(bytes: &[u8]) -> ContentDigest {
//!     ContentDigest::sha256(Sha256::digest(bytes).into())
//! }
//!
//! let mut cluster = MemoryCluster::new(sha256);
//! let srv_a = ProfileId(1);
//! let srv_b = ProfileId(2);
//! let att_a = cluster.add_server(srv_a);
//! let att_b = cluster.add_server(srv_b);
//!
//! let root_a = RootId::new("configs").unwrap();
//! let root_b = RootId::new("incoming").unwrap();
//! cluster.add_root(srv_a, root_a.clone(), Some(1024 * 1024));
//! cluster.add_root(srv_b, root_b.clone(), Some(1024 * 1024));
//! cluster.put_file(
//!     srv_a,
//!     &root_a,
//!     RelPath::parse_relative("app.toml").unwrap(),
//!     b"port = 8080\n".to_vec(),
//!     Some(1_700_000_100),
//!     Some("v1".into()),
//! );
//!
//! let mut panes = DualPaneManager::new(PaneLimits::default()).unwrap();
//! let req = panes.open_root(
//!     PaneSide::Left,
//!     att_a,
//!     ProjectRoot::new(root_a.clone(), ProjectId::new("web").unwrap(), "configs", false),
//!     EndpointLabels::new("srv-a.example", "ops", "web", "configs"),
//!     RelPath::root(),
//! );
//! let resp = cluster.execute_page_request(&req);
//! panes.apply_page(PaneSide::Left, resp);
//!
//! let file = RawName::from_str_checked("app.toml").unwrap();
//! panes.pane_mut(PaneSide::Left).select_single(&file).unwrap();
//!
//! let mut carrier = VirtualCarrier::new(CarrierId(1), CarrierLimits::default()).unwrap();
//! carrier.load_from_pane(panes.pane(PaneSide::Left)).unwrap();
//!
//! let dest = DestinationContext::new(
//!     att_b,
//!     ProjectId::new("worker").unwrap(),
//!     root_b.clone(),
//!     RelPath::root(),
//!     EndpointLabels::new("srv-b.example", "deploy", "worker", "incoming"),
//!     cluster.free_bytes(srv_b, &root_b),
//!     cluster.existing_entries_in(srv_b, &root_b, &RelPath::root()),
//! );
//!
//! let plan = TransferPlan::build(&carrier, dest).unwrap();
//! assert!(plan.is_ready_to_start());
//!
//! let mut queue =
//!     TransferQueue::from_plan(TransferId(1), carrier.id(), &plan, TransferLimits::default())
//!         .unwrap();
//! queue.start();
//! cluster.drive_queue(&mut queue, 32);
//!
//! assert_eq!(queue.summary().confirmed, 1);
//! assert_eq!(
//!     cluster.read_file_bytes(srv_b, &root_b, &RelPath::parse_relative("app.toml").unwrap()),
//!     Some(b"port = 8080\n".as_slice())
//! );
//! // Source file remains untouched.
//! assert_eq!(
//!     cluster.read_file_bytes(srv_a, &root_a, &RelPath::parse_relative("app.toml").unwrap()),
//!     Some(b"port = 8080\n".as_slice())
//! );
//! ```

pub mod browser;
pub mod carrier;
pub mod deed;
pub mod error;
pub mod ids;
pub mod memory;
pub mod path;
pub mod plan;
pub mod preview;
pub mod transfer;
pub mod views;

pub use browser::{
    ApplyPageOutcome, BackOutcome, DirEntry, DirErrorKind, DirStatus, DualPaneManager, FilePane,
    HARD_MAX_CACHED_DIRS, HARD_MAX_CACHED_ENTRIES, HARD_MAX_ENTRIES_PER_DIR, HARD_MAX_FILTER_CHARS,
    HARD_MAX_HISTORY, PageCursor, PagePayload, PageRequest, PageResponse, PaneLimits, PaneLocation,
    PaneWindow, SortField, SortOrder, SortSpec, StaleReason, VisibleRow,
};
pub use carrier::{
    CarrierIndicator, CarrierItem, CarrierLimits, CarrierLoadReport, CarrierSource,
    CarrierVisualState, HARD_MAX_CARRIER_ITEMS, PublicCarrierView, VirtualCarrier,
};
pub use deed::{
    DeedHiddenBy, DeedKind, DeedState, MAX_DEED_DELETE_BATCH, NamePlatform, NameReject,
    POSIX_NAME_MAX_BYTES, WINDOWS_NAME_MAX_UTF16, entry_hidden_by, is_bidi_char,
    is_forbidden_control_char, is_transfer_temp_name, is_windows_reserved_name, validate_new_name,
    validate_raw_name_on_platform,
};
pub use error::{FilesError, PathError};
pub use ids::{
    AttemptId, CarrierId, ContentDigest, DigestAlgorithm, EndpointLabels, EntryKind, FileVersion,
    JobId, OpenDirId, OperationId, PaneSide, ProfileId, ProjectId, ProjectRoot, RequestId, RootId,
    TransferId,
};
pub use memory::{CommitDropMode, MemoryCluster};
pub use path::{
    MAX_COMPONENT_BYTES, MAX_DISPLAY_CHARS, MAX_PATH_BYTES, MAX_PATH_DEPTH, MAX_SORT_KEY_CHARS,
    RawName, RelPath, mark_visually_ambiguous,
};
pub use plan::{
    ConflictResolution, DestinationContext, ExistingDestEntry, PlanConflict, PlanItem, SpaceStatus,
    StaleDecisionReason, TransferPlan,
};
pub use preview::{
    ApplyPreviewOutcome, FilePreview, HARD_MAX_HEX_SAMPLE_BYTES, HARD_MAX_PREVIEW_BYTES,
    LineEndingStyle, PreviewContent, PreviewErrorKind, PreviewLimits, PreviewPayload,
    PreviewRequest, PreviewResponse, PreviewState,
};
pub use transfer::{
    AdapterCommand, AdapterEvent, AdapterEventKind, AdapterFailureKind, EventOutcome,
    HARD_MAX_CHUNK_SIZE_BYTES, HARD_MAX_CONCURRENT_JOBS, HARD_MAX_QUEUE_JOBS, InterruptReason,
    InterruptedDestChoice, JobStatus, MIN_CHUNK_SIZE_BYTES, PostInterruptAction, ReconcileReport,
    ResumeInspection, TransferFailureReason, TransferJob, TransferLimits, TransferQueue,
    TransferSide, TransferSummary, UncertainReason,
};
pub use views::{
    MonitorId, PaneView, PersonalCarrierItemView, PersonalCarrierView, PersonalJobView,
    PersonalTransferView, RoomTransferView, TransferDiagnostic, TransferMonitorHub,
};
