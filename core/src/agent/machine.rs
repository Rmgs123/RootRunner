use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};

use super::projects::label;

/// One reading of the server for every participant.
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
#[serde(deny_unknown_fields)]
pub struct Machine {
    pub hostname: String,
    pub os: String,
    pub uptime_seconds: u64,
    pub cores: u32,
    /// Averages for 1, 5 and 15 minutes.
    pub load: [f32; 3],
    pub cpu_percent: f32,
    pub memory_used: u64,
    pub memory_total: u64,
    /// The file system mounted at `/`.
    pub disk_used: u64,
    pub disk_total: u64,
}

impl Machine {
    pub(crate) fn valid(&self) -> bool {
        label(&self.hostname, 255)
            && label(&self.os, 128)
            && self.load.iter().all(|n| n.is_finite() && *n >= 0.0)
            && (0.0..=100.0).contains(&self.cpu_percent)
            && self.memory_used <= self.memory_total
            && self.disk_used <= self.disk_total
    }
}

pub(super) const PERIOD: Duration = Duration::from_secs(2);

type Source = Box<dyn FnMut() -> Option<Machine> + Send>;

/// Reads the machine on demand, at most once per period for all channels.
/// Nobody watching means no reads at all.
pub(super) struct Meter {
    source: Source,
    last: Option<(Instant, Option<Machine>)>,
}

impl Meter {
    pub(super) fn new(source: impl FnMut() -> Option<Machine> + Send + 'static) -> Self {
        Self {
            source: Box::new(source),
            last: None,
        }
    }

    pub(super) fn read(&mut self) -> Option<Machine> {
        if let Some((at, machine)) = &self.last
            && at.elapsed() < PERIOD
        {
            return machine.clone();
        }
        let machine = (self.source)().filter(Machine::valid);
        self.last = Some((Instant::now(), machine.clone()));
        machine
    }
}
