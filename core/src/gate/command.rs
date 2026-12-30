//! One non-interactive SSH channel per call. No shell prompts or replay.
use super::{Reply, Run, UNKNOWN};
use crate::{Attempt, ssh::Remote};
use russh::{Channel, ChannelMsg, client};
use serde_json::json;
use std::{collections::VecDeque, time::Duration};
use tokio::time::timeout;

const HALF: usize = 8192;
const BEFORE: &str =
    "Команда не отправлена. Проверьте подключение SSH и разрешение запускать команды.";

#[derive(Default)]
struct Output {
    first: Vec<u8>,
    last: VecDeque<u8>,
    cut: bool,
}
impl Output {
    fn push(&mut self, bytes: &[u8]) {
        let n = bytes.len().min(HALF - self.first.len());
        self.first.extend_from_slice(&bytes[..n]);
        let rest = &bytes[n..];
        let excess = (self.last.len() + rest.len()).saturating_sub(HALF);
        self.cut |= excess != 0;
        self.last.drain(..excess.min(self.last.len()));
        self.last.extend(&rest[rest.len().saturating_sub(HALF)..]);
    }
    fn text(mut self) -> String {
        if self.cut {
            self.first.extend_from_slice("\n…\n".as_bytes());
        }
        self.first.extend(self.last);
        String::from_utf8_lossy(&self.first).into_owned()
    }
}

async fn execute(
    channel: &mut Channel<client::Msg>,
    jump: bool,
    command: &str,
) -> Result<serde_json::Value, ()> {
    let payload = format!("{}\n{command}", command.len());
    channel.data(payload.as_bytes()).await.map_err(|_| ())?;
    channel.eof().await.map_err(|_| ())?;
    let (mut out, mut err) = (Output::default(), Output::default());
    let mut trailer = Vec::new();
    let mut status = None;
    loop {
        match channel.wait().await {
            Some(ChannelMsg::Data { data }) => out.push(&data),
            Some(ChannelMsg::ExtendedData { data, ext: 1 }) => {
                if jump {
                    // Hold back exactly three bytes, even across packet boundaries.
                    trailer.extend_from_slice(&data);
                    let n = trailer.len().saturating_sub(3);
                    err.push(&trailer[..n]);
                    trailer.drain(..n);
                } else {
                    err.push(&data);
                }
            }
            Some(ChannelMsg::ExitStatus { exit_status }) if status.is_none() => {
                status = Some(exit_status)
            }
            Some(ChannelMsg::WindowAdjusted { .. } | ChannelMsg::Eof) => {}
            Some(ChannelMsg::Close) | None => break,
            _ => return Err(()),
        }
    }
    let code = match (jump, status) {
        (false, Some(code @ 0..=255)) => code,
        (true, Some(0)) if trailer.len() == 3 && trailer.iter().all(u8::is_ascii_digit) => {
            u32::from(
                std::str::from_utf8(&trailer)
                    .map_err(|_| ())?
                    .parse::<u8>()
                    .map_err(|_| ())?,
            )
        }
        _ => return Err(()),
    };
    let truncated = out.cut || err.cut;
    Ok(json!({"code":code,"stdout":out.text(),"stderr":err.text(),"truncated":truncated}))
}

pub(super) async fn run(remote: &Remote, attempt: Attempt, args: Run) -> Reply {
    let (mut channel, jump) = timeout(Duration::from_secs(15), remote.exec_channel(attempt))
        .await
        .map_err(|_| BEFORE)?
        .map_err(|_| BEFORE)?;
    let result = timeout(
        Duration::from_secs(args.timeout_s.unwrap_or(30).into()),
        execute(&mut channel, jump, &args.command),
    )
    .await;
    let _ = timeout(Duration::from_millis(250), channel.close()).await;
    result.map_err(|_| UNKNOWN)?.map_err(|_| UNKNOWN.into())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn keeps_both_ends_even_across_chunks() {
        let mut o = Output::default();
        o.push(b"start");
        o.push(&vec![b'x'; 5 * HALF]);
        o.push(b"finish");
        assert!(o.cut);
        let s = o.text();
        assert!(s.starts_with("start") && s.ends_with("finish") && s.len() == 2 * HALF + 5);
        let mut exact = Output::default();
        exact.push(&vec![b'a'; 2 * HALF]);
        assert!(!exact.cut);
        assert_eq!(exact.text().len(), 2 * HALF);
    }
}
