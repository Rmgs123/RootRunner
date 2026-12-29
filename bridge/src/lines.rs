//! Где открыть ещё одну оболочку. sshd по умолчанию даёт десять каналов на соединение, и часть из них нужна миру, файлам
//! и установке. Поэтому на основном соединении оболочек немного, а для остальных открываются дополнительные.

use std::sync::Arc;

use rootrunner_core::{
    Attempt, Phase, Version,
    ssh::{Profile, Remote, Secrets},
};
use tokio::sync::{Mutex, OwnedSemaphorePermit, RwLock, Semaphore};

use crate::{engine::code, store::Server};

/// Оболочек на основном соединении и на каждом дополнительном.
const MAIN: usize = 4;
const EXTRA: usize = 8;
const MOST: usize = 6;

type Shared = Arc<RwLock<Remote>>;

struct Line {
    remote: Shared,
    attempt: Attempt,
    seats: Arc<Semaphore>,
}

/// Место для оболочки. Освобождается вместе с ней.
pub(crate) struct Seat {
    pub remote: Shared,
    pub attempt: Attempt,
    seats: Arc<Semaphore>,
    _permit: OwnedSemaphorePermit,
}

impl Seat {
    /// Сервер не дал канал раньше ожидаемого: новых оболочек здесь больше не открываем.
    pub fn full(&self) {
        self.seats.close();
    }
}

pub(crate) struct Lines {
    server: Server,
    version: Version,
    secrets: Secrets,
    lines: Mutex<Vec<Line>>,
}

impl Lines {
    pub fn new(
        remote: Shared,
        attempt: Attempt,
        server: Server,
        version: Version,
        secrets: Secrets,
    ) -> Self {
        let main = Line {
            remote,
            attempt,
            seats: Arc::new(Semaphore::new(MAIN)),
        };
        Self {
            server,
            version,
            secrets,
            lines: Mutex::new(vec![main]),
        }
    }

    /// Свободное место или новый вход с теми же данными и той же проверкой ключа сервера.
    pub async fn seat(&self) -> Result<Seat, &'static str> {
        let mut lines = self.lines.lock().await;
        let mut kept = Vec::with_capacity(lines.len());
        for (at, line) in lines.drain(..).enumerate() {
            if at == 0 || ready(&line.remote).await {
                kept.push(line);
            }
        }
        *lines = kept;
        if let Some(seat) = lines.iter().find_map(take) {
            return Ok(seat);
        }
        if lines.len() >= MOST {
            return Err("channel");
        }
        let failed = |error| code(&error).1;
        let profile = Profile::from_json(&self.server.profile()).map_err(failed)?;
        let mut remote = Remote::new(profile, self.version.clone());
        remote.set_secrets(self.secrets.clone());
        let attempt = remote.connect().await.map_err(failed)?;
        lines.push(Line {
            remote: Arc::new(RwLock::new(remote)),
            attempt,
            seats: Arc::new(Semaphore::new(EXTRA)),
        });
        lines.last().and_then(take).ok_or("channel")
    }

    /// Дополнительные соединения живут не дольше основного.
    pub async fn close(&self) {
        for line in self.lines.lock().await.drain(1..) {
            let _ = line.remote.write().await.close(line.attempt).await;
        }
    }
}

fn take(line: &Line) -> Option<Seat> {
    let permit = line.seats.clone().try_acquire_owned().ok()?;
    Some(Seat {
        remote: line.remote.clone(),
        attempt: line.attempt,
        seats: line.seats.clone(),
        _permit: permit,
    })
}

async fn ready(remote: &Shared) -> bool {
    let phases = remote.read().await.phases();
    matches!(&*phases.borrow(), Phase::Basic | Phase::Shared)
}
