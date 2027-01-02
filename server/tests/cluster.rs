// SPDX-License-Identifier: MPL-2.0
//! SYNC-019: real servers of one family compact their journals.
//!
//! What needs a clock that jumps by days (deletions, a member silent for 30
//! days) is in `pa-sync/tests/cluster.rs` and in the Docker stand
//! (`tools/qa/cluster/`).

use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use pa_library::rusqlite::Connection;
use pa_model::{MediaKey, MediaKind};
use pa_server::auth::{Auth, NewUser};
use pa_server::config::{FamilyConfig, MetadataConfig, TlsConfig};
use pa_server::sync::Hub;
use pa_server::{Config, Server};
use pa_sync::{Hlc, Op, OpBody, OpId};
use tokio::sync::oneshot;
use tokio::task::JoinHandle;

type Task = JoinHandle<Result<(), pa_server::Error>>;

struct Node {
    data: PathBuf,
    port: u16,
    peers: Vec<String>,
    hub: Option<Hub>,
    auth: Option<Auth>,
    running: Option<(oneshot::Sender<()>, Task)>,
}

impl Node {
    fn new(dir: &Path, name: &str, peers: &[&Node]) -> Self {
        let data = dir.join(name);
        std::fs::create_dir_all(&data).unwrap();
        let port = std::net::TcpListener::bind("127.0.0.1:0")
            .unwrap()
            .local_addr()
            .unwrap()
            .port();
        Self {
            data,
            port,
            peers: peers
                .iter()
                .map(|p| format!("http://127.0.0.1:{}", p.port))
                .collect(),
            hub: None,
            auth: None,
            running: None,
        }
    }

    async fn start(&mut self) {
        let mut config = Config {
            listen: SocketAddr::from(([127, 0, 0, 1], self.port)),
            metadata: MetadataConfig {
                enabled: false,
                ..Default::default()
            },
            tls: TlsConfig {
                enabled: false,
                ..Default::default()
            },
            family: FamilyConfig {
                key: Some("a family key for the cluster test".into()),
                peers: self.peers.clone(),
                discover: false,
            },
            ..Config::default()
        };
        config.sync.compact_secs = 0;
        config.sync.exchange_secs = 1;
        let server = Server::bind(&config, &self.data).await.unwrap();
        self.hub = Some(server.hub().clone());
        self.auth = Some(server.auth().clone());
        let (stop, stopped) = oneshot::channel::<()>();
        let task = tokio::spawn(server.run(async {
            let _ = stopped.await;
        }));
        self.running = Some((stop, task));
    }

    async fn stop(&mut self) {
        let (stop, task) = self.running.take().expect("running");
        let _ = stop.send(());
        task.await.unwrap().unwrap();
        self.hub = None;
        self.auth = None;
    }

    fn hub(&self) -> &Hub {
        self.hub.as_ref().expect("running")
    }

    /// Whether the account `name` is here.
    async fn has_account(&self, name: &str) -> bool {
        let users = self.auth.as_ref().expect("running").users().await.unwrap();
        users.iter().any(|u| u.name == name)
    }

    fn id(&self) -> String {
        self.hub().hub_id().to_owned()
    }

    async fn play(&self, film: u32, positions: std::ops::RangeInclusive<u64>) {
        let ops = positions
            .map(|n| Op {
                aliases: Vec::new(),
                op_id: OpId::new_v7(),
                hlc: Hlc {
                    wall_ms: 1_760_000_000_000 + n,
                    counter: 0,
                    device: self.id(),
                },
                body: OpBody::ProgressUpsert {
                    profile: "default".into(),
                    key: format!("tmdb:movie:{film}").parse::<MediaKey>().unwrap(),
                    kind: MediaKind::Movie,
                    position_ms: n,
                    duration_ms: None,
                },
            })
            .collect();
        self.hub().originate(ops).await;
    }

    /// Returns how many entries were folded and dropped.
    async fn compact(&self) -> (usize, usize) {
        let hub = self.hub().clone();
        let done = tokio::task::spawn_blocking(move || hub.compact())
            .await
            .unwrap()
            .unwrap();
        (done.folded, done.gone.len())
    }

    /// Rows of the journal, the log and the kept entries.
    fn rows(&self) -> [i64; 3] {
        let conn = Connection::open(self.data.join("sync.sqlite3")).unwrap();
        ["journal", "node_log", "node_kept"].map(|t| {
            conn.query_row(&format!("SELECT count(*) FROM {t}"), [], |r| r.get(0))
                .unwrap()
        })
    }

    /// The other members have everything this server holds, and said so.
    async fn acked(&self, members: usize) {
        wait("the members have it all", || {
            let rows = self.hub().cluster_rows();
            rows.len() == members && rows.iter().all(|r| r.lag_ops == 0)
        })
        .await;
    }
}

async fn wait(what: &str, f: impl Fn() -> bool) {
    let started = Instant::now();
    while !f() {
        assert!(started.elapsed() < Duration::from_secs(30), "{what}");
        tokio::time::sleep(Duration::from_millis(100)).await;
    }
}

#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn servers_compact_and_a_fourth_joins() {
    let tmp = tempfile::tempdir().unwrap();
    let mut a = Node::new(tmp.path(), "a", &[]);
    let mut b = Node::new(tmp.path(), "b", &[&a]);
    // C knows only B: what A holds of it goes through B.
    let mut c = Node::new(tmp.path(), "c", &[&b]);
    a.start().await;
    b.start().await;
    c.start().await;

    a.play(1, 1..=30).await;
    c.play(2, 1..=10).await;
    a.acked(2).await;
    c.acked(2).await;
    assert_eq!(a.compact().await, (40, 38));
    assert_eq!(a.rows(), [2, 0, 2]);

    // C is off: what it did not get stays.
    let (b_id, c_id) = (b.id(), c.id());
    c.stop().await;
    a.play(1, 31..=35).await;
    wait("B has it", || b.hub().vector() == a.hub().vector()).await;
    assert_eq!(a.compact().await.0, 0);
    // Back, it catches up, and only then the entries go.
    c.start().await;
    a.acked(2).await;
    assert_eq!(a.compact().await.0, 5);

    // A fourth server joins from the compacted journals.
    let mut d = Node::new(tmp.path(), "d", &[&a]);
    d.start().await;
    wait("D has it all", || d.hub().vector() == a.hub().vector()).await;
    assert_eq!(d.rows(), [2, 0, 2]);
    d.play(3, 1..=3).await;
    d.acked(3).await;
    wait("C has D's", || c.hub().vector() == d.hub().vector()).await;

    // C is gone for good.
    c.stop().await;
    a.play(1, 36..=40).await;
    wait("D has it", || d.hub().vector() == a.hub().vector()).await;
    wait("B has it", || b.hub().vector() == a.hub().vector()).await;
    // D's three are everywhere, C has not got A's five.
    wait("the others said so", || {
        let rows = a.hub().cluster_rows();
        rows.iter().filter(|r| r.lag_ops == 0).count() == 2
    })
    .await;
    assert_eq!(a.compact().await.0, 3);
    let hub = a.hub().clone();
    let id = c_id.clone();
    assert!(
        tokio::task::spawn_blocking(move || hub.remove_member(&id))
            .await
            .unwrap()
    );
    assert_eq!(a.compact().await.0, 5);
    // The list reaches the others and survives a restart.
    let listed = |n: &Node, id: &str| n.hub().cluster_rows().iter().any(|r| r.node == id);
    wait("B forgets C", || !listed(&b, &c_id)).await;
    wait("D forgets C", || !listed(&d, &c_id)).await;
    a.stop().await;
    a.start().await;
    assert!(listed(&a, &b_id) && !listed(&a, &c_id));
    // It was away while the logs were cut: it takes the base and is back.
    c.start().await;
    wait("C is back", || listed(&a, &c_id)).await;
    wait("C has it all", || c.hub().vector() == a.hub().vector()).await;
    wait("every server says its name", || {
        !a.hub().cluster_rows().iter().any(|r| r.name.is_empty())
    })
    .await;
    for n in [&mut a, &mut b, &mut c, &mut d] {
        n.stop().await;
    }
}

/// Position, "watched" and time of a film in the library of a server.
fn shown(n: &Node, film: u32) -> Option<(i64, bool, i64)> {
    let conn = Connection::open(n.data.join("library.sqlite3")).unwrap();
    conn.query_row(
        "SELECT position_ms, watched, updated_at_ms FROM progress WHERE media_key = ?1",
        [format!("tmdb:movie:{film}")],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )
    .ok()
}

/// SYNC-020: servers that were apart show the same, though each got the
/// changes in another order, and a library that lost a row (a full disk, a
/// kill between the two files) gets it back from the journal.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn libraries_show_the_same_in_any_order() {
    const T: u64 = 1_760_000_000_000;
    let tmp = tempfile::tempdir().unwrap();
    let mut a = Node::new(tmp.path(), "a", &[]);
    let mut b = Node::new(tmp.path(), "b", &[&a]);
    let key: MediaKey = "tmdb:movie:1".parse().unwrap();
    let op = |n: &Node, at: u64, body: OpBody| Op {
        aliases: Vec::new(),
        op_id: OpId::new_v7(),
        hlc: Hlc {
            wall_ms: T + at,
            counter: 0,
            device: n.id(),
        },
        body,
    };
    // A alone: watched, then played again. B alone: unmarked in between.
    a.start().await;
    let watched = OpBody::Watched {
        profile: "default".into(),
        key: key.clone(),
    };
    let ops = vec![op(&a, 10, watched)];
    a.hub().originate(ops).await;
    a.play(1, 30..=30).await;
    a.stop().await;
    b.start().await;
    let unmarked = OpBody::Unwatch {
        profile: "default".into(),
        key,
    };
    let ops = vec![op(&b, 20, unmarked)];
    b.hub().originate(ops).await;
    a.start().await;
    a.acked(1).await;
    b.acked(1).await;
    let want = Some((30, false, i64::try_from(T).unwrap() + 30));
    wait("both show the same", || {
        shown(&a, 1) == want && shown(&b, 1) == want
    })
    .await;

    b.stop().await;
    Connection::open(b.data.join("library.sqlite3"))
        .unwrap()
        .execute("DELETE FROM progress", [])
        .unwrap();
    b.start().await;
    assert_eq!(shown(&b, 1), want);
    a.stop().await;
    b.stop().await;
}

/// BUG-789: B is killed soon after it met C. It must still know C when it
/// starts again: a deletion that C has not seen stays until C has it, or
/// C's older mark would come back on B and not on A, which still holds the
/// deletion.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_killed_server_remembers_the_members_it_met() {
    const T: u64 = 1_760_000_000_000;
    let tmp = tempfile::tempdir().unwrap();
    let mut a = Node::new(tmp.path(), "a", &[]);
    let mut b = Node::new(tmp.path(), "b", &[&a]);
    let mut c = Node::new(tmp.path(), "c", &[&b]);
    let key: MediaKey = "tmdb:movie:1".parse().unwrap();
    let profile = || "default".to_owned();
    let op = |n: &Node, at: u64, body: OpBody| Op {
        aliases: Vec::new(),
        op_id: OpId::new_v7(),
        hlc: Hlc {
            wall_ms: T + at,
            counter: 0,
            device: n.id(),
        },
        body,
    };

    // B meets C. The name comes in B's own words, which it says only to a
    // member it has written down.
    b.start().await;
    c.start().await;
    wait("B greets C", || {
        let rows = c.hub().cluster_rows();
        rows.iter().any(|r| !r.name.is_empty())
    })
    .await;
    // What a kill -9 leaves of B: a stop in order would save everything.
    let (db, killed) = (b.data.join("sync.sqlite3"), tmp.path().join("killed"));
    Connection::open(&db)
        .unwrap()
        .execute("VACUUM INTO ?1", [killed.to_str().unwrap()])
        .unwrap();
    c.stop().await;
    b.stop().await;
    for left in ["sync.sqlite3-wal", "sync.sqlite3-shm"] {
        let _ = std::fs::remove_file(b.data.join(left));
    }
    std::fs::rename(&killed, &db).unwrap();

    // C alone: watched. Then, without C, A and B: unmarked later.
    c.start().await;
    let watched = OpBody::Watched {
        profile: profile(),
        key: key.clone(),
    };
    c.hub().originate(vec![op(&c, 10, watched)]).await;
    c.stop().await;
    a.start().await;
    b.start().await;
    b.play(1, 5..=5).await;
    let unmarked = OpBody::Unwatch {
        profile: profile(),
        key,
    };
    b.hub().originate(vec![op(&b, 20, unmarked)]).await;
    let a_id = a.id();
    wait("A has it all and B knows the time", || {
        let rows = b.hub().cluster_rows();
        rows.iter().any(|r| r.node == a_id && r.lag_ops == 0)
            && a.hub().vector() == b.hub().vector()
            && pa_sync::skew::ClusterTime::global().is_measured()
    })
    .await;
    // Two rounds are enough to drop a deletion that everybody has.
    b.compact().await;
    b.compact().await;

    c.start().await;
    wait("all have C's mark", || {
        let all = a.hub().vector();
        all.0.len() == 2 && all == b.hub().vector() && all == c.hub().vector()
    })
    .await;
    let marks = [&a, &b, &c].map(|n| shown(n, 1).map(|(_, watched, _)| watched));
    assert_eq!(marks, [Some(false); 3]);
    for n in [&mut a, &mut b, &mut c] {
        n.stop().await;
    }
}

/// BUG-912: a new member gets the accounts only once it is written down.
/// With an account people change things on it, and a server that crashed in
/// between would forget it and drop deletions it has not seen.
#[tokio::test(flavor = "multi_thread", worker_threads = 4)]
async fn a_new_member_is_written_down_before_it_gets_the_accounts() {
    let tmp = tempfile::tempdir().unwrap();
    let mut b = Node::new(tmp.path(), "b", &[]);
    let mut c = Node::new(tmp.path(), "c", &[&b]);
    b.start().await;
    b.auth
        .as_ref()
        .unwrap()
        .create_user(NewUser {
            name: "Kira".into(),
            role: None,
            password: Some("kira's own password".into()),
            pin: None,
        })
        .await
        .unwrap();

    // B cannot write for now (it waits up to 5 s for the lock).
    let disk = Connection::open(b.data.join("sync.sqlite3")).unwrap();
    disk.execute_batch("BEGIN IMMEDIATE").unwrap();
    c.start().await;
    let b_id = b.id();
    wait("C is linked to B", || {
        c.hub().cluster_rows().iter().any(|r| r.node == b_id)
    })
    .await;
    tokio::time::sleep(Duration::from_millis(1500)).await;
    assert!(
        !c.has_account("Kira").await,
        "C has the accounts, and B would not remember it after a crash"
    );

    disk.execute_batch("ROLLBACK").unwrap();
    let started = Instant::now();
    while !c.has_account("Kira").await {
        assert!(started.elapsed() < Duration::from_secs(30), "no account");
        tokio::time::sleep(Duration::from_millis(5)).await;
    }
    let saved: String = disk
        .query_row(
            "SELECT value FROM hub_meta WHERE key = 'cluster'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert!(saved.contains(&c.id()), "B wrote C down: {saved}");
    b.stop().await;
    c.stop().await;
}
