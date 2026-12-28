use std::collections::BTreeMap;
use std::fmt;

use serde::{Deserialize, Serialize};

use crate::browser::{DirStatus, FilePane, PaneWindow, SortSpec};
use crate::carrier::{CarrierIndicator, CarrierVisualState, PublicCarrierView, VirtualCarrier};
use crate::error::FilesError;
use crate::ids::{CarrierId, EndpointLabels, JobId, PaneSide, TransferId};
use crate::preview::PreviewState;
use crate::transfer::{JobStatus, PostInterruptAction, TransferQueue, TransferSummary};

/// Identifier of a 3D monitor or room screen displaying a transfer view.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
pub struct MonitorId(pub String);

impl MonitorId {
    pub fn new(id: impl Into<String>) -> Self {
        Self(id.into())
    }
}

/// Personal view of one file-browser pane for the local user's cabinet UI.
///
/// Private to the local client; never sent to shared rooms or MCP.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PaneView {
    pub side: PaneSide,
    pub bound: bool,
    pub labels: Option<EndpointLabels>,
    pub display_path: String,
    pub status: DirStatus,
    pub sort: SortSpec,
    pub show_hidden: bool,
    pub filter: String,
    pub can_go_up: bool,
    pub can_go_back: bool,
    pub selected_count: usize,
    pub window: PaneWindow,
    pub preview: PreviewState,
}

impl PaneView {
    /// Captures a windowed view of `pane` in O(limit) without cloning the full catalog.
    pub fn capture(pane: &FilePane, offset: usize, limit: usize) -> Self {
        let (bound, labels, display_path) = match pane.location() {
            Some(loc) => (true, Some(loc.labels.clone()), loc.path.display_path()),
            None => (false, None, "/".to_owned()),
        };
        Self {
            side: pane.side(),
            bound,
            labels,
            display_path,
            status: pane.status().clone(),
            sort: pane.sort_spec(),
            show_hidden: pane.show_hidden(),
            filter: pane.filter().to_owned(),
            can_go_up: pane.can_go_up(),
            can_go_back: pane.can_go_back(),
            selected_count: pane.selected_names().len(),
            window: pane.window(offset, limit),
            preview: pane.preview().clone(),
        }
    }
}

impl fmt::Debug for PaneView {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PaneView")
            .field("side", &self.side)
            .field("bound", &self.bound)
            .field("status", &self.status)
            .field("selected_count", &self.selected_count)
            .field("visible_rows", &self.window.rows.len())
            .finish()
    }
}

/// Personal item entry shown only in the local user's virtual flash-drive drawer.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersonalCarrierItemView {
    pub display_name: String,
    pub display_path: String,
    pub size: u64,
}

/// Personal detailed view of a virtual carrier (local UI only; never shared or sent to MCP).
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersonalCarrierView {
    pub carrier_id: CarrierId,
    pub source_labels: Option<EndpointLabels>,
    pub item_count: usize,
    pub total_bytes: Option<u64>,
    pub cached_payload_bytes: usize,
    pub items: Vec<PersonalCarrierItemView>,
}

impl PersonalCarrierView {
    pub fn from_carrier(carrier: &VirtualCarrier) -> Self {
        Self {
            carrier_id: carrier.id(),
            source_labels: carrier.source().map(|s| s.labels.clone()),
            item_count: carrier.len(),
            total_bytes: carrier.total_bytes_checked().ok(),
            cached_payload_bytes: carrier.cached_payload_bytes(),
            items: carrier
                .items()
                .iter()
                .map(|i| PersonalCarrierItemView {
                    display_name: i.name.display_text(),
                    display_path: i.source_path.display_path(),
                    size: i.size,
                })
                .collect(),
        }
    }
}

impl fmt::Debug for PersonalCarrierView {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PersonalCarrierView")
            .field("carrier_id", &self.carrier_id)
            .field("item_count", &self.item_count)
            .field("total_bytes", &self.total_bytes)
            .finish()
    }
}

/// Personal per-job status line for the local transfer panel (never shared or sent to MCP).
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersonalJobView {
    pub job_id: JobId,
    pub source_display_name: String,
    pub target_display_name: String,
    pub verified_bytes: u64,
    pub total_bytes: u64,
    pub progress_percent: u8,
    pub status: JobStatus,
    pub available_actions: Vec<PostInterruptAction>,
}

/// Personal transfer panel view showing full local details, missing-source state,
/// and actionable post-interrupt choices. Never exported to shared rooms or MCP.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct PersonalTransferView {
    pub transfer_id: TransferId,
    pub carrier_id: CarrierId,
    pub source_labels: EndpointLabels,
    pub dest_labels: EndpointLabels,
    pub dest_display_path: String,
    pub source_available: bool,
    pub dest_available: bool,
    pub summary: TransferSummary,
    pub jobs: Vec<PersonalJobView>,
}

impl PersonalTransferView {
    pub fn from_queue(queue: &TransferQueue) -> Self {
        let (_, _, _, dest_dir) = queue.dest_endpoint();
        let jobs = queue
            .jobs()
            .iter()
            .map(|job| {
                let available_actions = match &job.status {
                    JobStatus::Interrupted {
                        available_actions, ..
                    }
                    | JobStatus::Uncertain {
                        available_actions, ..
                    } => available_actions.clone(),
                    JobStatus::Paused => vec![
                        PostInterruptAction::VerifyAndResume,
                        PostInterruptAction::RestartFromScratch,
                        PostInterruptAction::Cancel,
                    ],
                    _ => Vec::new(),
                };
                PersonalJobView {
                    job_id: job.id,
                    source_display_name: job.source_name.display_text(),
                    target_display_name: job.target_name.display_text(),
                    verified_bytes: job.verified_offset,
                    total_bytes: job.total_bytes,
                    progress_percent: job.progress_percent(),
                    status: job.status.clone(),
                    available_actions,
                }
            })
            .collect();

        Self {
            transfer_id: queue.transfer_id(),
            carrier_id: queue.carrier_id(),
            source_labels: queue.source_labels().clone(),
            dest_labels: queue.dest_labels().clone(),
            dest_display_path: dest_dir.display_path(),
            source_available: queue.source_connected(),
            dest_available: queue.dest_connected(),
            summary: queue.summary(),
            jobs,
        }
    }
}

impl fmt::Debug for PersonalTransferView {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("PersonalTransferView")
            .field("transfer_id", &self.transfer_id)
            .field("source_available", &self.source_available)
            .field("dest_available", &self.dest_available)
            .field("summary", &self.summary)
            .finish()
    }
}

/// Sanitized read-only transfer view for room monitors in 3D (shared across rooms).
///
/// Structurally contains ZERO host addresses, usernames, file names, paths, or
/// arbitrary source strings.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct RoomTransferView {
    pub transfer_id: TransferId,
    pub carrier_id: CarrierId,
    pub summary: TransferSummary,
    pub source_available: bool,
    pub dest_available: bool,
    pub needs_user_decision: bool,
    pub visual_state: CarrierVisualState,
    pub indicator: CarrierIndicator,
}

impl RoomTransferView {
    pub fn from_queue(queue: &TransferQueue) -> Self {
        let summary = queue.summary();
        let public = queue.public_carrier_view();
        let needs_user_decision = queue.jobs().iter().any(|j| {
            matches!(
                j.status,
                JobStatus::Uncertain { .. }
                    | JobStatus::Interrupted {
                        needs_decision: true,
                        ..
                    }
            )
        });
        Self {
            transfer_id: queue.transfer_id(),
            carrier_id: queue.carrier_id(),
            summary,
            source_available: queue.source_connected(),
            dest_available: queue.dest_connected(),
            needs_user_decision,
            visual_state: public.visual_state,
            indicator: public.indicator,
        }
    }
}

/// Safe diagnostic snapshot for bug reports and telemetry without leaking any
/// private paths, filenames, hostnames, or usernames.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub struct TransferDiagnostic {
    pub transfer_id: TransferId,
    pub carrier_id: CarrierId,
    pub active_jobs: usize,
    pub pending_commands: usize,
    pub source_connected: bool,
    pub dest_connected: bool,
    pub summary: TransferSummary,
    pub public_carrier: PublicCarrierView,
}

impl TransferDiagnostic {
    pub fn from_queue(queue: &TransferQueue) -> Self {
        Self {
            transfer_id: queue.transfer_id(),
            carrier_id: queue.carrier_id(),
            active_jobs: queue.active_count(),
            pending_commands: queue.pending_command_count(),
            source_connected: queue.source_connected(),
            dest_connected: queue.dest_connected(),
            summary: queue.summary(),
            public_carrier: queue.public_carrier_view(),
        }
    }
}

/// Coordinates read-only monitor bindings across rooms for active transfers.
///
/// Switching a 3D monitor or viewing the same transfer from two different rooms
/// never creates a second transfer or duplicates jobs.
#[derive(Default)]
pub struct TransferMonitorHub {
    transfers: BTreeMap<TransferId, TransferQueue>,
    monitor_bindings: BTreeMap<MonitorId, TransferId>,
}

impl TransferMonitorHub {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn register_transfer(&mut self, queue: TransferQueue) -> TransferId {
        let id = queue.transfer_id();
        self.transfers.insert(id, queue);
        id
    }

    pub fn transfer_count(&self) -> usize {
        self.transfers.len()
    }

    pub fn transfer(&self, id: TransferId) -> Option<&TransferQueue> {
        self.transfers.get(&id)
    }

    pub fn transfer_mut(&mut self, id: TransferId) -> Option<&mut TransferQueue> {
        self.transfers.get_mut(&id)
    }

    /// Binds or switches a 3D monitor to observe an existing transfer without
    /// modifying or duplicating any jobs.
    pub fn bind_monitor(
        &mut self,
        monitor: MonitorId,
        transfer_id: TransferId,
    ) -> Result<(), FilesError> {
        if !self.transfers.contains_key(&transfer_id) {
            return Err(FilesError::InvalidIdentifier("unknown transfer id"));
        }
        self.monitor_bindings.insert(monitor, transfer_id);
        Ok(())
    }

    pub fn unbind_monitor(&mut self, monitor: &MonitorId) {
        self.monitor_bindings.remove(monitor);
    }

    pub fn bound_transfer_id(&self, monitor: &MonitorId) -> Option<TransferId> {
        self.monitor_bindings.get(monitor).copied()
    }

    pub fn room_view_for_monitor(&self, monitor: &MonitorId) -> Option<RoomTransferView> {
        let id = self.monitor_bindings.get(monitor)?;
        self.transfers.get(id).map(RoomTransferView::from_queue)
    }

    pub fn personal_view_for_monitor(&self, monitor: &MonitorId) -> Option<PersonalTransferView> {
        let id = self.monitor_bindings.get(monitor)?;
        self.transfers.get(id).map(PersonalTransferView::from_queue)
    }

    pub fn public_carrier_for_transfer(&self, id: TransferId) -> Option<PublicCarrierView> {
        self.transfers
            .get(&id)
            .map(TransferQueue::public_carrier_view)
    }
}

impl fmt::Debug for TransferMonitorHub {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("TransferMonitorHub")
            .field("transfer_count", &self.transfers.len())
            .field("bound_monitors", &self.monitor_bindings.len())
            .finish()
    }
}
