use super::*;
use serde_json::json;

#[test]
fn rejects_extra_fields() {
    assert!(
        serde_json::from_str::<Remove>(r#"{"server":1,"id":"a","base":1,"gentle":false}"#).is_err()
    );
    let put = |extra: serde_json::Value| {
        let mut item = json!({"id":"i","kind":"rack","look":"tall","mm":[0,0,0]});
        item.as_object_mut()
            .unwrap()
            .extend(extra.as_object().unwrap().clone());
        serde_json::from_value::<Put>(json!({"server":1,"project":"sample","items":[item]}))
    };
    assert!(put(json!({})).is_ok() && put(json!({"base":2,"yaw":90})).is_ok());
    assert!(put(json!({"gentle":false})).is_err());
}

#[test]
fn nested_server_data_is_never_an_instruction() {
    let value = session::data(json!({"rows":[{"name":"a\u{1b}\r\u{202e}b\n"}]}));
    assert_eq!(value, json!({"untrusted_data":{"rows":[{"name":"ab\n"}]}}));
}

#[tokio::test]
async fn full_session_pool_does_not_block_an_existing_client_or_shutdown() {
    let dir = tempfile::tempdir().unwrap();
    let gate = Gate::start(dir.path(), Version::new(0, 4, 0)).unwrap();
    let clients: Vec<_> = (0..9).map(|_| Connector::new(dir.path())).collect();
    let list = || Call::Servers(Empty {});
    for c in &clients[..8] {
        assert!(c.call(list()).await.is_ok());
    }
    // Parallel calls of one assistant wait for each other instead of failing.
    let (a, b, c) = tokio::join!(
        clients[0].call(list()),
        clients[0].call(list()),
        clients[0].call(list())
    );
    assert!(a.is_ok() && b.is_ok() && c.is_ok());
    assert!(clients[8].call(list()).await.unwrap_err().contains("лимит"));
    assert!(clients[0].call(list()).await.is_ok());
    tokio::time::timeout(std::time::Duration::from_secs(2), gate.shutdown())
        .await
        .unwrap()
        .unwrap();
}
