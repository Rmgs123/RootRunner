//! One question to the agent from a program on the same server. The caller's
//! identity comes from the Unix socket, exactly as for an SSH participant.
use std::io;

use tokio::io::{AsyncRead, AsyncWrite};

use super::{
    Error, Machine, Project, Report,
    wire::{self, Request, Response},
};

/// A whole answer of the agent for somebody who may not even open its socket.
pub const DENIED: &[u8] = b"\0\0\0\x13{\"result\":\"denied\"}";

#[derive(Debug, thiserror::Error)]
pub enum CallError {
    #[error("the agent did not answer: {0}")]
    Io(#[from] io::Error),
    #[error("this user is not in the RootRunner access list")]
    Denied,
    #[error("the running agent is release {0}, restart rootrunner-agent.service")]
    Release(String),
    #[error("{0}")]
    Refused(Error),
}

#[derive(Debug)]
pub struct Status {
    pub editable: bool,
    pub machine: Option<Machine>,
    pub projects: Vec<Project>,
}

async fn call(
    stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
    release: &str,
    request: &Request,
) -> Result<(bool, Response), CallError> {
    let hello = Request::Hello {
        release: release.into(),
    };
    let editable = match wire::exchange(stream, &hello).await? {
        Response::Welcome { editable, .. } => editable,
        Response::Denied => return Err(CallError::Denied),
        Response::Version { release } => return Err(CallError::Release(release)),
        _ => return Err(io::Error::from(io::ErrorKind::InvalidData).into()),
    };
    match wire::exchange(stream, request).await? {
        Response::Denied => Err(CallError::Denied),
        Response::Refused { reason } => Err(CallError::Refused(reason.into())),
        response => Ok((editable, response)),
    }
}

pub async fn status(
    stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
    release: &str,
) -> Result<Status, CallError> {
    match call(stream, release, &Request::Watch { wait: false }).await? {
        (
            editable,
            Response::World {
                machine,
                projects: Some(projects),
                ..
            },
        ) => Ok(Status {
            editable,
            machine,
            projects,
        }),
        _ => Err(io::Error::from(io::ErrorKind::InvalidData).into()),
    }
}

pub async fn deploy(
    stream: &mut (impl AsyncRead + AsyncWrite + Unpin),
    release: &str,
    report: Report,
) -> Result<(), CallError> {
    match call(stream, release, &Request::Deploy { report }).await? {
        (_, Response::Done) => Ok(()),
        _ => Err(io::Error::from(io::ErrorKind::InvalidData).into()),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[tokio::test]
    async fn the_prepared_denial_is_a_complete_frame() {
        let mut input = DENIED;
        assert!(matches!(
            wire::hear(&mut input).await.unwrap(),
            Response::Denied
        ));
        assert!(input.is_empty());
    }
}
