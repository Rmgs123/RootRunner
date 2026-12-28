use std::{fs, thread, time::Duration, time::Instant};

use rootrunner_core::agent::Machine;
use rustix::fs::statvfs;

/// CPU time spent and CPU time available since boot, in ticks.
type Ticks = (u64, u64);

pub(super) struct Sampler {
    last: Option<(Instant, Ticks)>,
}

impl Sampler {
    pub(super) fn new() -> Self {
        Self { last: None }
    }

    pub(super) fn read(&mut self) -> Option<Machine> {
        // After a pause without watchers the average since the last reading
        // describes the pause. Measure a short fresh interval instead.
        let base = match self.last {
            Some((at, ticks)) if at.elapsed() < Duration::from_secs(15) => ticks,
            _ => {
                let ticks = cpu(&proc("stat")?)?.0;
                thread::sleep(Duration::from_millis(250));
                ticks
            }
        };
        let (ticks, cores) = cpu(&proc("stat")?)?;
        self.last = Some((Instant::now(), ticks));

        let (memory_total, available) = memory(&proc("meminfo")?)?;
        let disk = statvfs("/").ok()?;
        let block = disk.f_frsize;
        Some(Machine {
            hostname: proc("sys/kernel/hostname")?.trim().into(),
            os: os_name(&fs::read_to_string("/etc/os-release").unwrap_or_default()),
            uptime_seconds: uptime(&proc("uptime")?)?,
            cores,
            load: load(&proc("loadavg")?)?,
            cpu_percent: percent(base, ticks),
            memory_used: memory_total.saturating_sub(available),
            memory_total,
            disk_used: block.saturating_mul(disk.f_blocks.saturating_sub(disk.f_bfree)),
            disk_total: block.saturating_mul(disk.f_blocks),
        })
    }
}

fn proc(name: &str) -> Option<String> {
    fs::read_to_string(format!("/proc/{name}")).ok()
}

fn cpu(stat: &str) -> Option<(Ticks, u32)> {
    let mut lines = stat.lines();
    // user nice system idle iowait irq softirq steal. Guest time that follows
    // is already part of user time.
    let fields: Vec<u64> = lines
        .next()?
        .strip_prefix("cpu ")?
        .split_whitespace()
        .take(8)
        .map(|field| field.parse().ok())
        .collect::<Option<_>>()?;
    let idle = fields.get(3)? + fields.get(4)?;
    let total: u64 = fields.iter().sum();
    let cores = lines.take_while(|line| line.starts_with("cpu")).count();
    Some(((total - idle, total), cores as u32))
}

fn percent(from: Ticks, to: Ticks) -> f32 {
    let total = to.1.saturating_sub(from.1);
    if total == 0 {
        return 0.0;
    }
    let busy = to.0.saturating_sub(from.0).min(total);
    (busy as f64 * 100.0 / total as f64) as f32
}

fn memory(info: &str) -> Option<(u64, u64)> {
    let bytes = |name: &str| {
        let rest = info.lines().find_map(|line| line.strip_prefix(name))?;
        let kib: u64 = rest.trim().strip_suffix(" kB")?.trim().parse().ok()?;
        kib.checked_mul(1024)
    };
    Some((bytes("MemTotal:")?, bytes("MemAvailable:")?))
}

fn uptime(text: &str) -> Option<u64> {
    text.split('.').next()?.trim().parse().ok()
}

fn load(text: &str) -> Option<[f32; 3]> {
    let mut fields = text.split_whitespace().map(|field| field.parse().ok());
    Some([fields.next()??, fields.next()??, fields.next()??])
}

fn os_name(release: &str) -> String {
    release
        .lines()
        .find_map(|line| line.strip_prefix("PRETTY_NAME="))
        .map(|name| name.trim_matches('"'))
        .filter(|name| !name.is_empty())
        .unwrap_or("Linux")
        .into()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn kernel_text_becomes_numbers_and_unknown_text_becomes_nothing() {
        let stat = "cpu  100 0 50 800 50 0 0 0 30 0\ncpu0 1 0 0 0\ncpu1 1 0 0 0\nintr 5\n";
        assert_eq!(cpu(stat), Some(((150, 1000), 2)));
        assert_eq!(cpu("cpu  1 2\n"), None);
        assert_eq!(percent((150, 1000), (200, 1200)), 25.0);
        assert_eq!(percent((150, 1000), (150, 1000)), 0.0);
        // iowait may step back between two readings.
        assert_eq!(percent((150, 1000), (140, 1010)), 0.0);
        let info = "MemTotal:        2048 kB\nMemFree: 1 kB\nMemAvailable:    512 kB\n";
        assert_eq!(memory(info), Some((2048 * 1024, 512 * 1024)));
        assert_eq!(memory("MemTotal: 1 kB\n"), None);
        assert_eq!(uptime("3725.51 90.0\n"), Some(3725));
        assert_eq!(load("0.50 1.25 2.00 1/90 5\n"), Some([0.5, 1.25, 2.0]));
        assert_eq!(
            os_name("ID=x\nPRETTY_NAME=\"Ubuntu 24.04\"\n"),
            "Ubuntu 24.04"
        );
        assert_eq!(os_name(""), "Linux");
    }

    #[test]
    fn this_machine_can_be_read() {
        let machine = Sampler::new().read().unwrap();
        assert!(machine.cores > 0 && machine.memory_total > 0 && machine.disk_total > 0);
        assert!((0.0..=100.0).contains(&machine.cpu_percent));
    }
}
