//! Moves one file in blocks. Many requests travel at once, otherwise every
//! block would cost a round trip. The number in flight follows the observed
//! delay, so that a slow link keeps room for terminals.
use std::{
    collections::VecDeque,
    sync::{Arc, Mutex},
    time::{Duration, Instant},
};

use rootrunner_files::TransferSide;
use sha2::{Digest, Sha256};
use tokio::{
    sync::{oneshot, watch},
    task::JoinHandle,
};

use super::{Fault, OpenFile, held};

/// How far the copy may run ahead of the chunk that was asked for.
const AHEAD: u64 = 4 * 1024 * 1024;

struct Flight<T> {
    since: Instant,
    len: u64,
    task: JoinHandle<Result<T, Fault>>,
}

/// Requests of one kind in the order of their offsets.
struct Line<T> {
    flights: VecDeque<Flight<T>>,
    bytes: u64,
    window: u64,
    most: u64,
    least: u64,
    /// Shortest time seen: the round trip without a queue.
    base: Duration,
}

impl<T: Send + 'static> Line<T> {
    fn new(file: &OpenFile) -> Self {
        let block = u64::from(file.block());
        let most = if file.is_remote() { AHEAD } else { 4 * block };
        Self {
            flights: VecDeque::new(),
            bytes: 0,
            window: most.min(1024 * 1024),
            most,
            least: 2 * block,
            base: Duration::MAX,
        }
    }

    fn has_room(&self) -> bool {
        self.bytes < self.window
    }

    fn push(&mut self, len: u64, work: impl Future<Output = Result<T, Fault>> + Send + 'static) {
        self.bytes += len;
        self.flights.push_back(Flight {
            since: Instant::now(),
            len,
            task: tokio::spawn(work),
        });
    }

    /// Waits for the oldest request. Safe to cancel.
    async fn next(&mut self) -> (u64, Result<T, Fault>) {
        let Some(front) = self.flights.front_mut() else {
            return std::future::pending().await;
        };
        let result = (&mut front.task).await.unwrap_or(Err(Fault::Io));
        let (len, took) = (front.len, front.since.elapsed());
        self.flights.pop_front();
        self.bytes -= len;
        self.base = self.base.min(took);
        let queued = took - self.base;
        if queued < Duration::from_millis(300) {
            self.window = (self.window + len).min(self.most);
        } else if queued > Duration::from_millis(600) {
            self.window = (self.window - self.window / 8).max(self.least);
        }
        (len, result)
    }

    async fn drain(&mut self) {
        while let Some(flight) = self.flights.pop_front() {
            let _ = flight.task.await;
        }
    }
}

/// Reads `from..to` in order. Stops early at the end of the file and returns
/// the offset it reached.
pub(super) async fn read_through(
    file: &OpenFile,
    from: u64,
    to: u64,
    mut each: impl FnMut(&[u8]),
) -> Result<u64, Fault> {
    let block = u64::from(file.block());
    let mut line = Line::new(file);
    let (mut asked, mut done) = (from, from);
    while done < to {
        while asked < to && line.has_room() {
            let len = block.min(to - asked);
            line.push(len, read(file, asked, len));
            asked += len;
        }
        let (len, bytes) = line.next().await;
        let bytes = bytes?;
        each(&bytes);
        done += bytes.len() as u64;
        if (bytes.len() as u64) < len {
            break;
        }
    }
    Ok(done)
}

fn read(
    file: &OpenFile,
    offset: u64,
    len: u64,
) -> impl Future<Output = Result<Vec<u8>, Fault>> + Send + 'static {
    let file = file.clone();
    async move { file.read_at(offset, len as u32).await }
}

pub(super) struct Digests {
    pub(super) source: Sha256,
    /// Of the bytes read back from the destination after they were written.
    pub(super) temp: Sha256,
}

#[derive(Clone, Copy)]
struct Progress {
    written: u64,
    failure: Option<(TransferSide, Fault)>,
    finished: bool,
}

/// Copies in the background from `start` towards `total`, never further than
/// `AHEAD` beyond the last wanted offset.
pub(super) struct Pump {
    /// End of the last chunk that was confirmed or is being waited for.
    pub(super) next: u64,
    wanted: watch::Sender<u64>,
    progress: watch::Receiver<Progress>,
    shared: Arc<Results>,
    stop: Option<oneshot::Sender<()>>,
    task: JoinHandle<()>,
}

#[derive(Default)]
struct Results {
    /// Digest state at every block border since the last wanted offset.
    marks: Mutex<VecDeque<(u64, Sha256)>>,
    digests: Mutex<Option<Digests>>,
}

pub(super) struct Plan {
    pub(super) source: OpenFile,
    pub(super) temp: OpenFile,
    pub(super) start: u64,
    /// Digest of everything before `start`, the same on both sides.
    pub(super) before: Sha256,
    /// Chunks are expected to end at multiples of this from `start`.
    pub(super) chunk: u64,
    pub(super) total: u64,
}

impl Pump {
    pub(super) fn start(plan: Plan) -> Self {
        let (wanted, limit) = watch::channel(plan.start);
        let (report, progress) = watch::channel(Progress {
            written: plan.start,
            failure: None,
            finished: false,
        });
        let (stop, stopped) = oneshot::channel();
        let shared = Arc::new(Results::default());
        Self {
            next: plan.start,
            wanted,
            progress,
            stop: Some(stop),
            task: tokio::spawn(run(plan, limit, report, shared.clone(), stopped)),
            shared,
        }
    }

    /// Waits until everything up to `end` is acknowledged by the destination.
    /// Returns the digest of the file up to that offset.
    pub(super) async fn advance(
        &mut self,
        end: u64,
    ) -> Result<Option<Sha256>, (TransferSide, Fault)> {
        self.next = end;
        let _ = self.wanted.send(end);
        self.wait(|progress| progress.written >= end).await?;
        let mut marks = held(&self.shared.marks);
        while marks.front().is_some_and(|(at, _)| *at < end) {
            marks.pop_front();
        }
        Ok(marks
            .front()
            .filter(|(at, _)| *at == end)
            .map(|(_, digest)| digest.clone()))
    }

    /// Waits until the whole file has been read back.
    pub(super) async fn finish(&mut self) -> Result<Digests, (TransferSide, Fault)> {
        self.wait(|progress| progress.finished).await?;
        held(&self.shared.digests)
            .take()
            .ok_or((TransferSide::Destination, Fault::Io))
    }

    async fn wait(
        &mut self,
        enough: impl Fn(&Progress) -> bool,
    ) -> Result<(), (TransferSide, Fault)> {
        let state = self
            .progress
            .wait_for(|progress| enough(progress) || progress.failure.is_some())
            .await
            .map(|state| *state)
            .map_err(|_| (TransferSide::Destination, Fault::Io))?;
        match state.failure {
            Some(failure) if !enough(&state) => Err(failure),
            _ => Ok(()),
        }
    }

    /// Returns after the last request has been answered, so that nothing is
    /// written to the file any more.
    pub(super) async fn stop(mut self) {
        drop(self.stop.take());
        let _ = (&mut self.task).await;
    }
}

async fn run(
    plan: Plan,
    mut wanted: watch::Receiver<u64>,
    report: watch::Sender<Progress>,
    shared: Arc<Results>,
    mut stopped: oneshot::Receiver<()>,
) {
    let mut reads = Line::new(&plan.source);
    let mut writes = Line::new(&plan.temp);
    let mut backs = Line::new(&plan.temp);
    let work = copy(
        &plan,
        &mut wanted,
        &report,
        &shared,
        (&mut reads, &mut writes, &mut backs),
    );
    let result = tokio::select! {
        result = work => result,
        _ = &mut stopped => Err((TransferSide::Destination, Fault::Io)),
    };
    tokio::join!(reads.drain(), writes.drain(), backs.drain());
    report.send_modify(|progress| match result {
        Ok(()) => progress.finished = true,
        Err(failure) => progress.failure = Some(failure),
    });
}

async fn copy(
    plan: &Plan,
    wanted: &mut watch::Receiver<u64>,
    report: &watch::Sender<Progress>,
    shared: &Results,
    (reads, writes, backs): (&mut Line<Vec<u8>>, &mut Line<()>, &mut Line<Vec<u8>>),
) -> Result<(), (TransferSide, Fault)> {
    use TransferSide::{Destination, Source};
    let block = u64::from(plan.source.block().min(plan.temp.block()));
    let mut source = plan.before.clone();
    let mut temp = plan.before.clone();
    let [mut asked, mut sent, mut written, mut back, mut checked] = [plan.start; 5];
    let mut open = true;
    while checked < plan.total {
        let limit = wanted.borrow_and_update().saturating_add(AHEAD);
        while asked < plan.total.min(limit) && reads.has_room() {
            let border = plan.chunk - (asked - plan.start) % plan.chunk;
            let len = block.min(border).min(plan.total - asked);
            reads.push(len, read(&plan.source, asked, len));
            asked += len;
        }
        while back < written && backs.has_room() {
            let len = block.min(written - back);
            backs.push(len, read(&plan.temp, back, len));
            back += len;
        }
        tokio::select! {
            (len, bytes) = reads.next(), if writes.has_room() => {
                let bytes = bytes.map_err(|fault| (Source, fault))?;
                if bytes.len() as u64 != len {
                    // Shorter than planned. The check before the resumption
                    // will tell that the source has changed.
                    return Err((Source, Fault::Io));
                }
                source.update(&bytes);
                held(&shared.marks).push_back((sent + len, source.clone()));
                let (file, at) = (plan.temp.clone(), sent);
                writes.push(len, async move { file.write_at(at, bytes).await });
                sent += len;
            }
            (len, done) = writes.next() => {
                done.map_err(|fault| (Destination, fault))?;
                written += len;
                report.send_modify(|progress| progress.written = written);
            }
            (len, bytes) = backs.next() => {
                let bytes = bytes.map_err(|fault| (Destination, fault))?;
                if bytes.len() as u64 != len {
                    return Err((Destination, Fault::Io));
                }
                temp.update(&bytes);
                checked += len;
            }
            changed = wanted.changed(), if open => open = changed.is_ok(),
        }
    }
    *held(&shared.digests) = Some(Digests { source, temp });
    Ok(())
}
