//! Download files of one Hugging Face repository into a hub cache.
//!
//! The result is the layout `hf download` writes and `hf cache ls` lists:
//!
//! ```text
//! <hub>/models--<owner>--<name>/
//!     blobs/<etag>                      the bytes, named by the server's etag
//!     snapshots/<commit>/<file>         -> ../../blobs/<etag>
//!     refs/<revision>                   the commit the revision named
//! ```
//!
//! The hub is shared with every other Hugging Face client on the machine, so
//! this writer only ever adds: it reuses blobs and links that are already
//! there, and the only file it removes is its own unfinished transfer. Every
//! transfer writes a file of its own
//! (`blobs/<etag>.<pid>-<nanos>-<n>.codescribe-incomplete`), so two downloads of
//! one blob never write into each other. A snapshot gets its links after
//! every blob has arrived and passed its checks, and the ref is written last,
//! so an interrupted download never leaves a snapshot that looks complete.

use std::fs;
use std::io::{Read, Write};
use std::path::{Component, Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::time::{Duration, SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result, anyhow};
use sha2::{Digest, Sha256};

/// Suffix of a blob this writer has not finished. Hugging Face's own clients
/// use `.incomplete`; a different suffix keeps their transfers and ours apart.
const UNFINISHED_SUFFIX: &str = ".codescribe-incomplete";

/// The transfer was stopped on request, so it is not a failure to report.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) struct HubDownloadCancelled;

impl std::fmt::Display for HubDownloadCancelled {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("download cancelled")
    }
}

impl std::error::Error for HubDownloadCancelled {}

/// What to fetch and where to put it.
pub(crate) struct HubDownload<'a> {
    /// Scheme and host of the hub, e.g. `https://huggingface.co`.
    pub endpoint: &'a str,
    /// The hub cache root (see `hf_cache::hub_write_root`).
    pub hub: &'a Path,
    /// Repository id, `owner/name`.
    pub repo: &'a str,
    /// Branch, tag or commit to resolve.
    pub revision: &'a str,
    /// Files to fetch, in the order their snapshot links are created. Put the
    /// file whose presence makes the snapshot usable last.
    pub files: &'a [&'a str],
}

/// The caller's knowledge of the content, applied before anything is promoted.
pub(crate) struct HubChecks<'a> {
    /// Checks one downloaded file (by repository file name) before it becomes
    /// a blob.
    pub file: &'a dyn Fn(&str, &Path) -> Result<()>,
    /// Checks the linked snapshot before the ref is written.
    pub snapshot: &'a dyn Fn(&Path) -> Result<()>,
}

/// What the resolve endpoint says about one file.
#[derive(Debug, Clone, PartialEq, Eq)]
struct RemoteFile {
    commit: String,
    etag: String,
    size: Option<u64>,
}

/// `models--owner--name`, the directory a repository gets inside a hub.
pub(crate) fn repo_directory_name(repo: &str) -> String {
    format!("models--{}", repo.replace('/', "--"))
}

/// Fetch `request.files` and return the snapshot directory that holds them.
///
/// `on_progress(file, bytes_done, bytes_total)` is called during each
/// transfer. `is_cancelled` is polled before each file and between body
/// chunks; when it answers `true` the unfinished blob is removed and the error
/// carries [`HubDownloadCancelled`]. `HF_TOKEN` is sent as bearer auth when
/// set, for gated repositories.
pub(crate) fn download_snapshot(
    request: &HubDownload<'_>,
    checks: &HubChecks<'_>,
    on_progress: &mut dyn FnMut(&str, u64, Option<u64>),
    is_cancelled: &dyn Fn() -> bool,
) -> Result<PathBuf> {
    for name in request.files {
        require_plain_file_name(name)?;
    }
    let user_agent = format!("codescribe/{}", env!("CARGO_PKG_VERSION"));
    // The commit and etag are headers of the resolve endpoint's own answer; a
    // followed redirect would show the CDN's headers instead.
    let probe = reqwest::blocking::Client::builder()
        .user_agent(&user_agent)
        .redirect(reqwest::redirect::Policy::none())
        .timeout(Duration::from_secs(60))
        .build()
        .context("build HTTP client for Hugging Face metadata")?;
    let token = std::env::var("HF_TOKEN")
        .ok()
        .map(|token| token.trim().to_string())
        .filter(|token| !token.is_empty());
    let mut transfer = Transfer {
        client: reqwest::blocking::Client::builder()
            .user_agent(&user_agent)
            .timeout(Duration::from_secs(60 * 30))
            .build()
            .context("build HTTP client for Hugging Face download")?,
        token: token.clone(),
        checks,
        on_progress,
        is_cancelled,
    };

    let repo_dir = request.hub.join(repo_directory_name(request.repo));
    let blobs = repo_dir.join("blobs");

    // Every file is read at one commit: the first answer names it, and the
    // rest are requested at that commit, so a push in between cannot mix two
    // revisions into one snapshot.
    let mut commit: Option<String> = None;
    let mut fetched: Vec<(&str, String)> = Vec::with_capacity(request.files.len());
    for name in request.files {
        if is_cancelled() {
            return Err(anyhow::Error::new(HubDownloadCancelled));
        }
        let revision = commit.as_deref().unwrap_or(request.revision);
        let url = format!(
            "{}/{}/resolve/{revision}/{name}",
            request.endpoint.trim_end_matches('/'),
            request.repo
        );
        let remote = probe_file(&probe, &url, token.as_deref())?;
        match &commit {
            Some(pinned) if pinned != &remote.commit => {
                return Err(anyhow!(
                    "{url} answered for commit {}, expected {pinned}",
                    remote.commit
                ));
            }
            Some(_) => {}
            None => commit = Some(remote.commit.clone()),
        }
        let pinned_url = format!(
            "{}/{}/resolve/{}/{name}",
            request.endpoint.trim_end_matches('/'),
            request.repo,
            remote.commit
        );
        transfer.fetch_blob(&pinned_url, name, &remote, &blobs)?;
        fetched.push((name, remote.etag));
    }
    let commit = commit.ok_or_else(|| anyhow!("no files were requested from {}", request.repo))?;

    let snapshot = repo_dir.join("snapshots").join(&commit);
    fs::create_dir_all(&snapshot).with_context(|| format!("create {}", snapshot.display()))?;
    for (name, etag) in &fetched {
        link_snapshot_file(&snapshot, name, etag)?;
    }
    if let Err(error) = (checks.snapshot)(&snapshot) {
        // A refused snapshot is unlinked: the cache is scanned by snapshot
        // directory, so one left behind would be offered as an installed
        // model. Its blobs stay and a later download reuses them.
        let _ = fs::remove_dir_all(&snapshot);
        return Err(error.context(format!(
            "downloaded snapshot {} is not usable",
            snapshot.display()
        )));
    }
    if request.revision != commit {
        write_ref(&repo_dir, request.revision, &commit)?;
    }
    Ok(snapshot)
}

/// Repository files are linked directly inside the snapshot directory; a name
/// that walks elsewhere is refused before it reaches the filesystem.
fn require_plain_file_name(name: &str) -> Result<()> {
    let mut components = Path::new(name).components();
    match (components.next(), components.next()) {
        (Some(Component::Normal(_)), None) => Ok(()),
        _ => Err(anyhow!("unsupported repository file name: {name}")),
    }
}

/// Lowercase hex of exactly one of `lengths`, or nothing. Commit and etag come
/// from the network and become path components, so nothing else is accepted.
fn hex_identifier(raw: &str, lengths: &[usize]) -> Option<String> {
    let value = raw.trim();
    let value = value.strip_prefix("W/").unwrap_or(value);
    let value = value.trim_matches('"');
    (lengths.contains(&value.len()) && value.bytes().all(|byte| byte.is_ascii_hexdigit()))
        .then(|| value.to_ascii_lowercase())
}

fn probe_file(
    client: &reqwest::blocking::Client,
    url: &str,
    token: Option<&str>,
) -> Result<RemoteFile> {
    let mut request = client.head(url);
    if let Some(token) = token {
        request = request.bearer_auth(token);
    }
    let response = request.send().with_context(|| format!("HEAD {url}"))?;
    let status = response.status();
    if !status.is_success() && !status.is_redirection() {
        return Err(anyhow!("HTTP {status} for {url}"));
    }
    let header = |name: &str| {
        response
            .headers()
            .get(name)
            .and_then(|value| value.to_str().ok())
    };
    let commit = header("x-repo-commit")
        .and_then(|value| hex_identifier(value, &[40]))
        .ok_or_else(|| anyhow!("{url} did not name a repository commit"))?;
    let etag = header("x-linked-etag")
        .or_else(|| header("etag"))
        .and_then(|value| hex_identifier(value, &[40, 64]))
        .ok_or_else(|| anyhow!("{url} did not name a content etag"))?;
    // A redirect's Content-Length describes the redirect, not the file.
    let size = header("x-linked-size")
        .or_else(|| {
            status
                .is_success()
                .then(|| header("content-length"))
                .flatten()
        })
        .and_then(|value| value.trim().parse::<u64>().ok());
    Ok(RemoteFile { commit, etag, size })
}

/// A blob that is already in the cache: a regular file (or a link to one, as
/// Xet storage writes) of the announced size.
fn blob_is_present(blob: &Path, size: Option<u64>) -> Option<u64> {
    let metadata = fs::metadata(blob).ok()?;
    (metadata.is_file() && size.is_none_or(|size| size == metadata.len())).then_some(metadata.len())
}

/// `blobs/<etag>.<pid>-<nanos>-<n>.codescribe-incomplete`: a name that belongs to
/// one transfer. The process id and counter keep transfers of this machine
/// apart; the time keeps a file left by an earlier process with a reused id
/// from being taken for this one.
fn unfinished_blob(blobs: &Path, etag: &str) -> PathBuf {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    let nanos = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |elapsed| elapsed.as_nanos());
    let n = NEXT.fetch_add(1, Ordering::Relaxed);
    blobs.join(format!(
        "{etag}.{}-{nanos}-{n}{UNFINISHED_SUFFIX}",
        std::process::id()
    ))
}

/// One download's HTTP client, credentials and callbacks.
struct Transfer<'a> {
    client: reqwest::blocking::Client,
    token: Option<String>,
    checks: &'a HubChecks<'a>,
    on_progress: &'a mut dyn FnMut(&str, u64, Option<u64>),
    is_cancelled: &'a dyn Fn() -> bool,
}

impl Transfer<'_> {
    /// Make sure `blobs/<etag>` holds the file, fetching it when it does not.
    fn fetch_blob(
        &mut self,
        url: &str,
        name: &str,
        remote: &RemoteFile,
        blobs: &Path,
    ) -> Result<()> {
        let blob = blobs.join(&remote.etag);
        if let Some(len) = blob_is_present(&blob, remote.size) {
            (self.on_progress)(name, len, Some(len));
            return Ok(());
        }
        fs::create_dir_all(blobs).with_context(|| format!("create {}", blobs.display()))?;
        let unfinished = unfinished_blob(blobs, &remote.etag);
        // `create_new` makes the file this transfer's own: no other transfer,
        // here or in another process, writes to it or removes it.
        // nosemgrep: rust.actix.path-traversal.tainted-path.tainted-path -- `unfinished` is the hub's blobs directory joined with a strictly hex etag, the process id, local counters and a constant suffix; no other remote data reaches the path.
        let file = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .open(&unfinished)
            .with_context(|| format!("create {}", unfinished.display()))?;
        let outcome = self
            .transfer_body(url, name, remote, file, &unfinished)
            .and_then(|done| {
                (self.checks.file)(name, &unfinished)
                    .with_context(|| format!("validate downloaded {name}"))?;
                // Another transfer of the same etag may have published first;
                // replacing its blob with these verified bytes is harmless.
                fs::rename(&unfinished, &blob).with_context(|| {
                    format!("rename {} → {}", unfinished.display(), blob.display())
                })?;
                Ok(done)
            });
        // The only place this transfer's file is removed: any failure after
        // `create_new` succeeded, a failed publication included. A name that
        // already existed failed above, before the file was ours.
        let done = match outcome {
            Ok(done) => done,
            Err(error) => {
                if let Err(remove) = fs::remove_file(&unfinished)
                    && remove.kind() != std::io::ErrorKind::NotFound
                {
                    tracing::warn!(error = %remove, "remove unfinished download {}", unfinished.display());
                }
                return Err(error);
            }
        };
        (self.on_progress)(name, done, Some(done));
        Ok(())
    }

    /// Stream one body into `file` (at `unfinished`) and hold it to the
    /// announced size and, for an LFS file whose etag is its SHA-256, to that
    /// digest.
    fn transfer_body(
        &mut self,
        url: &str,
        name: &str,
        remote: &RemoteFile,
        mut file: fs::File,
        unfinished: &Path,
    ) -> Result<u64> {
        let mut request = self.client.get(url);
        if let Some(token) = &self.token {
            request = request.bearer_auth(token);
        }
        let mut response = request
            .send()
            .with_context(|| format!("GET {url}"))?
            .error_for_status()
            .with_context(|| format!("HTTP error for {url}"))?;
        let total = remote.size.or(response.content_length());
        let mut digest = Sha256::new();
        let mut buffer = vec![0_u8; 1024 * 256];
        let mut done: u64 = 0;
        loop {
            if (self.is_cancelled)() {
                return Err(anyhow::Error::new(HubDownloadCancelled));
            }
            let read = response
                .read(&mut buffer)
                .with_context(|| format!("read body {url}"))?;
            if read == 0 {
                break;
            }
            file.write_all(&buffer[..read])
                .with_context(|| format!("write {}", unfinished.display()))?;
            digest.update(&buffer[..read]);
            done += read as u64;
            (self.on_progress)(name, done, total);
        }
        file.flush()?;
        drop(file);
        if let Some(size) = remote.size
            && size != done
        {
            return Err(anyhow!(
                "{name}: received {done} bytes, the repository announced {size}"
            ));
        }
        if remote.etag.len() == 64 {
            let actual = hex::encode(digest.finalize());
            if actual != remote.etag {
                return Err(anyhow!(
                    "{name}: SHA-256 {actual} does not match the repository's {}",
                    remote.etag
                ));
            }
        }
        Ok(done)
    }
}

/// Point `snapshots/<commit>/<name>` at its blob. A link that already leads to
/// a file is kept as it is; only a link that leads nowhere is replaced.
fn link_snapshot_file(snapshot: &Path, name: &str, etag: &str) -> Result<()> {
    let link = snapshot.join(name);
    let target = Path::new("..").join("..").join("blobs").join(etag);
    match fs::symlink_metadata(&link) {
        Ok(_) if fs::metadata(&link).is_ok_and(|metadata| metadata.is_file()) => return Ok(()),
        Ok(metadata) if metadata.file_type().is_symlink() => {
            fs::remove_file(&link)
                .with_context(|| format!("replace dangling link {}", link.display()))?;
        }
        Ok(_) => {
            return Err(anyhow!(
                "{} exists and is not a file of the snapshot",
                link.display()
            ));
        }
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
        Err(error) => return Err(error).with_context(|| format!("inspect {}", link.display())),
    }
    std::os::unix::fs::symlink(&target, &link)
        .with_context(|| format!("link {} → {}", link.display(), target.display()))
}

/// Record which commit `revision` named, as `hf` does after a download.
fn write_ref(repo_dir: &Path, revision: &str, commit: &str) -> Result<()> {
    require_plain_file_name(revision)?;
    let refs = repo_dir.join("refs");
    let path = refs.join(revision);
    if fs::read_to_string(&path).is_ok_and(|current| current.trim() == commit) {
        return Ok(());
    }
    fs::create_dir_all(&refs).with_context(|| format!("create {}", refs.display()))?;
    let unfinished = refs.join(format!("{revision}{UNFINISHED_SUFFIX}"));
    fs::write(&unfinished, commit).with_context(|| format!("write {}", unfinished.display()))?;
    fs::rename(&unfinished, &path)
        .with_context(|| format!("rename {} → {}", unfinished.display(), path.display()))
}

/// A local stand-in for the resolve endpoint, shared by the tests of this
/// module and of the callers that download through it.
#[cfg(test)]
pub(crate) mod test_hub {
    use super::*;
    use std::collections::HashMap;
    use std::net::{TcpListener, TcpStream};
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};

    #[derive(Clone)]
    pub(crate) struct Served {
        pub(crate) etag: String,
        pub(crate) body: Vec<u8>,
        /// Send only this many body bytes, then close the connection.
        pub(crate) cut_after: Option<usize>,
    }

    impl Served {
        /// A git-tracked file: the etag is an opaque 40-hex blob id.
        pub(crate) fn small(seed: u8, body: &[u8]) -> Self {
            Self {
                etag: hex::encode([seed; 20]),
                body: body.to_vec(),
                cut_after: None,
            }
        }

        /// An LFS file: the etag is the SHA-256 of the content.
        pub(crate) fn lfs(body: &[u8]) -> Self {
            Self {
                etag: hex::encode(Sha256::digest(body)),
                body: body.to_vec(),
                cut_after: None,
            }
        }
    }

    /// A local stand-in for the resolve endpoint. Answers `HEAD` with the
    /// headers the real one sends and `GET` with the body.
    pub(crate) struct MockHub {
        pub(crate) endpoint: String,
        requests: Arc<Mutex<Vec<String>>>,
        stop: Arc<AtomicBool>,
        worker: Option<std::thread::JoinHandle<()>>,
    }

    impl MockHub {
        pub(crate) fn start(commit: &str, files: HashMap<&'static str, Served>) -> Self {
            let listener = TcpListener::bind("127.0.0.1:0").unwrap();
            listener.set_nonblocking(true).unwrap();
            let endpoint = format!("http://{}", listener.local_addr().unwrap());
            let requests = Arc::new(Mutex::new(Vec::new()));
            let stop = Arc::new(AtomicBool::new(false));
            let commit: Arc<str> = Arc::from(commit);
            let files = Arc::new(files);
            let worker = {
                let requests = Arc::clone(&requests);
                let stop = Arc::clone(&stop);
                std::thread::spawn(move || {
                    while !stop.load(Ordering::SeqCst) {
                        match listener.accept() {
                            // One thread per connection: a body one client is
                            // slow to read never holds up another client.
                            Ok((stream, _)) => {
                                let commit = Arc::clone(&commit);
                                let files = Arc::clone(&files);
                                let requests = Arc::clone(&requests);
                                std::thread::spawn(move || {
                                    answer(stream, &commit, &files, &requests);
                                });
                            }
                            Err(_) => std::thread::sleep(Duration::from_millis(2)),
                        }
                    }
                })
            };
            Self {
                endpoint,
                requests,
                stop,
                worker: Some(worker),
            }
        }

        pub(crate) fn requests(&self) -> Vec<String> {
            self.requests.lock().unwrap().clone()
        }
    }

    impl Drop for MockHub {
        fn drop(&mut self) {
            self.stop.store(true, Ordering::SeqCst);
            if let Some(worker) = self.worker.take() {
                let _ = worker.join();
            }
        }
    }

    fn answer(
        mut stream: TcpStream,
        commit: &str,
        files: &HashMap<&'static str, Served>,
        requests: &Mutex<Vec<String>>,
    ) {
        stream.set_nonblocking(false).unwrap();
        let mut head = Vec::new();
        let mut byte = [0_u8; 1];
        while !head.ends_with(b"\r\n\r\n") {
            match stream.read(&mut byte) {
                Ok(1) => head.push(byte[0]),
                _ => return,
            }
        }
        let head = String::from_utf8_lossy(&head);
        let mut first = head.lines().next().unwrap_or("").split(' ');
        let (method, path) = (first.next().unwrap_or(""), first.next().unwrap_or(""));
        requests.lock().unwrap().push(format!("{method} {path}"));
        let name = path.rsplit('/').next().unwrap_or("");
        let Some(served) = files.get(name) else {
            let _ = stream.write_all(
                b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            );
            return;
        };
        let headers = format!(
            "HTTP/1.1 200 OK\r\nX-Repo-Commit: {commit}\r\nETag: \"{}\"\r\nX-Linked-Size: {}\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
            served.etag,
            served.body.len(),
            served.body.len()
        );
        let _ = stream.write_all(headers.as_bytes());
        if method == "GET" {
            let end = served.cut_after.unwrap_or(served.body.len());
            let _ = stream.write_all(&served.body[..end]);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::test_hub::{MockHub, Served};
    use super::*;
    use std::collections::HashMap;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, mpsc};
    use tempfile::TempDir;

    const COMMIT: &str = "41f01f3fe87f28c78e2fbf8b568835947dd65ed9";
    const REPO: &str = "fixture/whisper";

    fn fixture_files() -> HashMap<&'static str, Served> {
        HashMap::from([
            ("config.json", Served::small(1, b"{\"config\":true}")),
            ("tokenizer.json", Served::small(2, b"{\"tokenizer\":true}")),
            ("model.safetensors", Served::lfs(&[7_u8; 600_000])),
        ])
    }

    const FILES: [&str; 3] = ["config.json", "tokenizer.json", "model.safetensors"];

    fn accept_everything() -> HubChecks<'static> {
        HubChecks {
            file: &|_, _| Ok(()),
            snapshot: &|_| Ok(()),
        }
    }

    fn run(
        hub: &MockHub,
        cache: &Path,
        checks: &HubChecks<'_>,
        is_cancelled: &dyn Fn() -> bool,
    ) -> Result<PathBuf> {
        download_snapshot(
            &HubDownload {
                endpoint: &hub.endpoint,
                hub: cache,
                repo: REPO,
                revision: "main",
                files: &FILES,
            },
            checks,
            &mut |_, _, _| {},
            is_cancelled,
        )
    }

    fn unfinished_files(cache: &Path) -> Vec<PathBuf> {
        let blobs = cache.join(repo_directory_name(REPO)).join("blobs");
        fs::read_dir(blobs)
            .map(|entries| {
                entries
                    .flatten()
                    .map(|entry| entry.path())
                    .filter(|path| path.to_string_lossy().ends_with(UNFINISHED_SUFFIX))
                    .collect()
            })
            .unwrap_or_default()
    }

    #[test]
    fn download_writes_the_hub_layout_and_a_second_run_transfers_nothing() {
        let files = fixture_files();
        let hub = MockHub::start(COMMIT, files.clone());
        let cache = TempDir::new().unwrap();

        let snapshot = run(&hub, cache.path(), &accept_everything(), &|| false).unwrap();

        let repo_dir = cache.path().join("models--fixture--whisper");
        assert_eq!(snapshot, repo_dir.join("snapshots").join(COMMIT));
        for name in FILES {
            let served = &files[name];
            let blob = repo_dir.join("blobs").join(&served.etag);
            assert_eq!(fs::read(&blob).unwrap(), served.body, "{name}");
            let link = snapshot.join(name);
            assert!(
                fs::symlink_metadata(&link)
                    .unwrap()
                    .file_type()
                    .is_symlink(),
                "{name} must be a link into blobs"
            );
            assert_eq!(
                fs::read_link(&link).unwrap(),
                Path::new("../../blobs").join(&served.etag)
            );
            assert_eq!(fs::read(&link).unwrap(), served.body);
        }
        assert_eq!(
            fs::read_to_string(repo_dir.join("refs").join("main")).unwrap(),
            COMMIT
        );
        assert!(unfinished_files(cache.path()).is_empty());
        // The first answer pins the commit; every body is read at that commit.
        let first_run = hub.requests();
        assert_eq!(
            first_run[0],
            "HEAD /fixture/whisper/resolve/main/config.json"
        );
        assert!(
            first_run
                .iter()
                .filter(|line| line.starts_with("GET "))
                .all(|line| line.contains(&format!("/resolve/{COMMIT}/"))),
            "{first_run:?}"
        );

        let again = run(&hub, cache.path(), &accept_everything(), &|| false).unwrap();
        assert_eq!(again, snapshot);
        let second_run = &hub.requests()[first_run.len()..];
        assert!(
            second_run.iter().all(|line| line.starts_with("HEAD ")),
            "blobs already in the cache must not be fetched again: {second_run:?}"
        );
    }

    #[test]
    fn interrupted_transfer_leaves_no_snapshot_no_ref_and_no_unfinished_blob() {
        let mut files = fixture_files();
        files.get_mut("model.safetensors").unwrap().cut_after = Some(100_000);
        let weights_etag = files["model.safetensors"].etag.clone();
        let hub = MockHub::start(COMMIT, files);
        let cache = TempDir::new().unwrap();

        let error = run(&hub, cache.path(), &accept_everything(), &|| false).unwrap_err();
        assert!(
            error.downcast_ref::<HubDownloadCancelled>().is_none(),
            "{error:#}"
        );

        let repo_dir = cache.path().join("models--fixture--whisper");
        assert!(
            !repo_dir.join("snapshots").exists(),
            "no snapshot may appear before every blob has arrived"
        );
        assert!(!repo_dir.join("refs").exists());
        assert!(!repo_dir.join("blobs").join(weights_etag).exists());
        assert!(unfinished_files(cache.path()).is_empty());
    }

    #[test]
    fn cancelled_transfer_reports_cancellation_and_removes_its_unfinished_blob() {
        let hub = MockHub::start(COMMIT, fixture_files());
        let cache = TempDir::new().unwrap();
        let polls = std::cell::Cell::new(0_u32);

        // Lets the two small files through and stops inside the weights.
        let error = run(&hub, cache.path(), &accept_everything(), &|| {
            polls.set(polls.get() + 1);
            polls.get() > 7
        })
        .unwrap_err();

        assert!(
            error.downcast_ref::<HubDownloadCancelled>().is_some(),
            "{error:#}"
        );
        let repo_dir = cache.path().join("models--fixture--whisper");
        assert!(!repo_dir.join("snapshots").exists());
        assert!(!repo_dir.join("refs").exists());
        assert!(unfinished_files(cache.path()).is_empty());
    }

    #[test]
    fn content_that_does_not_match_its_sha256_etag_is_never_promoted() {
        let mut files = fixture_files();
        let honest = files["model.safetensors"].etag.clone();
        files.get_mut("model.safetensors").unwrap().body = vec![9_u8; 600_000];
        let hub = MockHub::start(COMMIT, files);
        let cache = TempDir::new().unwrap();

        let error = run(&hub, cache.path(), &accept_everything(), &|| false).unwrap_err();
        assert!(format!("{error:#}").contains("SHA-256"), "{error:#}");
        let repo_dir = cache.path().join("models--fixture--whisper");
        assert!(!repo_dir.join("blobs").join(honest).exists());
        assert!(!repo_dir.join("snapshots").exists());
        assert!(unfinished_files(cache.path()).is_empty());
    }

    #[test]
    fn file_refused_by_the_caller_is_removed_and_nothing_is_linked() {
        let hub = MockHub::start(COMMIT, fixture_files());
        let cache = TempDir::new().unwrap();
        let checks = HubChecks {
            file: &|name, _| {
                if name == "tokenizer.json" {
                    Err(anyhow!("not a tokenizer"))
                } else {
                    Ok(())
                }
            },
            snapshot: &|_| Ok(()),
        };

        let error = run(&hub, cache.path(), &checks, &|| false).unwrap_err();
        assert!(format!("{error:#}").contains("not a tokenizer"));
        let repo_dir = cache.path().join("models--fixture--whisper");
        assert!(!repo_dir.join("snapshots").exists());
        assert!(unfinished_files(cache.path()).is_empty());
    }

    #[test]
    fn snapshot_refused_by_the_caller_gets_no_ref() {
        let hub = MockHub::start(COMMIT, fixture_files());
        let cache = TempDir::new().unwrap();
        let checks = HubChecks {
            file: &|_, _| Ok(()),
            snapshot: &|_| Err(anyhow!("bundle does not load")),
        };

        let error = run(&hub, cache.path(), &checks, &|| false).unwrap_err();
        assert!(format!("{error:#}").contains("bundle does not load"));
        assert!(
            !cache
                .path()
                .join("models--fixture--whisper")
                .join("refs")
                .exists()
        );
    }

    #[test]
    fn commit_that_is_not_a_hash_is_refused_before_anything_is_written() {
        let hub = MockHub::start("../../../outside", fixture_files());
        let cache = TempDir::new().unwrap();

        let error = run(&hub, cache.path(), &accept_everything(), &|| false).unwrap_err();
        assert!(format!("{error:#}").contains("repository commit"));
        assert_eq!(fs::read_dir(cache.path()).unwrap().count(), 0);
    }

    #[test]
    fn identifiers_from_the_network_must_be_plain_hex() {
        assert_eq!(
            hex_identifier("\"AD2F44FF1ED66E12765B2392DC041469DB91A462\"", &[40]).as_deref(),
            Some("ad2f44ff1ed66e12765b2392dc041469db91a462")
        );
        assert_eq!(
            hex_identifier("W/\"ad2f44ff1ed66e12765b2392dc041469db91a462\"", &[40, 64]).as_deref(),
            Some("ad2f44ff1ed66e12765b2392dc041469db91a462")
        );
        assert_eq!(hex_identifier("../../blobs/x", &[40, 64]), None);
        assert_eq!(hex_identifier("abc", &[40, 64]), None);
        assert!(require_plain_file_name("config.json").is_ok());
        assert!(require_plain_file_name("../config.json").is_err());
        assert!(require_plain_file_name("nested/config.json").is_err());
    }

    /// The state an interrupted `hf download` leaves: a ref, a snapshot
    /// directory with a link whose blob never arrived, and another client's
    /// unfinished blob. The download completes the snapshot and touches
    /// nothing that is not its own.
    #[test]
    fn incomplete_foreign_snapshot_is_completed_and_foreign_files_are_kept() {
        let files = fixture_files();
        let hub = MockHub::start(COMMIT, files.clone());
        let cache = TempDir::new().unwrap();
        let repo_dir = cache.path().join("models--fixture--whisper");
        let snapshot = repo_dir.join("snapshots").join(COMMIT);
        fs::create_dir_all(&snapshot).unwrap();
        fs::create_dir_all(repo_dir.join("blobs")).unwrap();
        fs::create_dir_all(repo_dir.join("refs")).unwrap();
        fs::write(repo_dir.join("refs").join("main"), COMMIT).unwrap();
        let dangling = snapshot.join("config.json");
        std::os::unix::fs::symlink(
            Path::new("../../blobs").join(&files["config.json"].etag),
            &dangling,
        )
        .unwrap();
        let foreign_unfinished = repo_dir.join("blobs").join("deadbeef.incomplete");
        fs::write(&foreign_unfinished, b"another client's transfer").unwrap();
        let foreign_file = snapshot.join("README.md");
        fs::write(&foreign_file, b"kept").unwrap();
        let other_snapshot = repo_dir.join("snapshots").join("older");
        fs::create_dir_all(&other_snapshot).unwrap();
        fs::write(other_snapshot.join("config.json"), b"older").unwrap();

        let returned = run(&hub, cache.path(), &accept_everything(), &|| false).unwrap();

        assert_eq!(returned, snapshot);
        for name in FILES {
            assert_eq!(fs::read(snapshot.join(name)).unwrap(), files[name].body);
        }
        assert_eq!(
            fs::read(&foreign_unfinished).unwrap(),
            b"another client's transfer"
        );
        assert_eq!(fs::read(&foreign_file).unwrap(), b"kept");
        assert_eq!(
            fs::read(other_snapshot.join("config.json")).unwrap(),
            b"older"
        );
    }

    const RACE_FILE: &str = "model.safetensors";
    const RACE_SIZE: usize = 2 * 1024 * 1024;
    /// The first transfer stops once this much of the body is on disk.
    const RACE_FIRST_PAUSE: u64 = RACE_SIZE as u64 * 7 / 10;
    /// The second transfer stops once this much of the body is on disk.
    const RACE_SECOND_PAUSE: u64 = RACE_SIZE as u64 / 10;
    /// Bound on every wait between the two transfers.
    const RACE_STEP_TIMEOUT: Duration = Duration::from_secs(30);

    /// Never zero, so a hole in the file cannot pass for content.
    fn race_body() -> Vec<u8> {
        (0..RACE_SIZE)
            .map(|index| (index % 251) as u8 + 1)
            .collect()
    }

    fn download_race_file(
        endpoint: &str,
        cache: &Path,
        on_progress: &mut dyn FnMut(&str, u64, Option<u64>),
        is_cancelled: &dyn Fn() -> bool,
    ) -> Result<PathBuf> {
        download_snapshot(
            &HubDownload {
                endpoint,
                hub: cache,
                repo: REPO,
                revision: "main",
                files: &[RACE_FILE],
            },
            &accept_everything(),
            on_progress,
            is_cancelled,
        )
    }

    fn sha256_hex(bytes: &[u8]) -> String {
        hex::encode(Sha256::digest(bytes))
    }

    /// Length, digest and the span of bytes that differ from `expected`.
    fn describe_blob(bytes: Option<&[u8]>, expected: &[u8]) -> String {
        let Some(bytes) = bytes else {
            return "absent".to_string();
        };
        let span = bytes.len().max(expected.len());
        let differs = |index: &usize| bytes.get(*index) != expected.get(*index);
        let summary = format!("{} bytes, sha256 {}", bytes.len(), sha256_hex(bytes));
        let (Some(first), Some(last)) = ((0..span).find(differs), (0..span).rev().find(differs))
        else {
            return format!("{summary}, identical to the served body");
        };
        let differing = &bytes[first.min(bytes.len())..(last + 1).min(bytes.len())];
        format!(
            "{summary}, differs in [{first}, {}), {} of those bytes are zero",
            last + 1,
            differing.iter().filter(|byte| **byte == 0).count()
        )
    }

    /// Lets both transfers run to their end however the test leaves, so a
    /// failed step never leaves a thread waiting.
    struct ReleaseOnDrop {
        abort: Arc<AtomicBool>,
        second_paused: Option<mpsc::Sender<u64>>,
        release_second: Option<mpsc::Sender<()>>,
    }

    impl Drop for ReleaseOnDrop {
        fn drop(&mut self) {
            self.abort.store(true, Ordering::SeqCst);
            self.second_paused.take();
            self.release_second.take();
        }
    }

    /// Two downloads of one LFS file into one cache: the second starts while
    /// the first has 70% of the body on disk, writes 10% of its own, and is
    /// cancelled after the first has finished. Whatever lands in
    /// `blobs/<etag>` must hash to the etag, and a later download must publish
    /// bytes that do. `checks.file` accepts everything here, so this holds the
    /// bytes in the cache to their etag, not the model to being loadable.
    #[test]
    fn concurrent_downloads_of_one_blob_never_publish_bytes_that_miss_the_etag() {
        let body = race_body();
        let served = Served::lfs(&body);
        let etag = served.etag.clone();
        let hub = MockHub::start(COMMIT, HashMap::from([(RACE_FILE, served)]));
        let cache = TempDir::new().unwrap();

        let abort = Arc::new(AtomicBool::new(false));
        let cancel_second = Arc::new(AtomicBool::new(false));
        let (first_paused_tx, first_paused_rx) = mpsc::channel::<u64>();
        let (second_paused_tx, second_paused_rx) = mpsc::channel::<u64>();
        let (release_second_tx, release_second_rx) = mpsc::channel::<()>();
        let (first_done_tx, first_done_rx) = mpsc::channel();
        let (second_done_tx, second_done_rx) = mpsc::channel();
        let (paused_unfinished_tx, paused_unfinished_rx) = mpsc::channel::<Vec<PathBuf>>();
        let mut guard = ReleaseOnDrop {
            abort: Arc::clone(&abort),
            second_paused: Some(second_paused_tx),
            release_second: Some(release_second_tx),
        };

        {
            let (endpoint, cache, abort) = (
                hub.endpoint.clone(),
                cache.path().to_path_buf(),
                Arc::clone(&abort),
            );
            std::thread::spawn(move || {
                let mut paused = false;
                let mut second_paused_at = None;
                let result = download_race_file(
                    &endpoint,
                    &cache,
                    &mut |_, done, _| {
                        if !paused && done >= RACE_FIRST_PAUSE {
                            paused = true;
                            let _ = first_paused_tx.send(done);
                            second_paused_at =
                                second_paused_rx.recv_timeout(RACE_STEP_TIMEOUT).ok();
                        }
                    },
                    &|| abort.load(Ordering::SeqCst),
                );
                let _ =
                    first_done_tx.send((result.map_err(|e| format!("{e:#}")), second_paused_at));
            });
        }
        let first_paused_at = first_paused_rx
            .recv_timeout(RACE_STEP_TIMEOUT)
            .expect("the first transfer never had 70% of the body on disk");

        {
            let (endpoint, cache, abort, cancel_second) = (
                hub.endpoint.clone(),
                cache.path().to_path_buf(),
                Arc::clone(&abort),
                Arc::clone(&cancel_second),
            );
            let second_paused_tx = guard.second_paused.take().unwrap();
            std::thread::spawn(move || {
                let mut paused = false;
                let result = download_race_file(
                    &endpoint,
                    &cache,
                    &mut |_, done, _| {
                        if !paused && done >= RACE_SECOND_PAUSE {
                            paused = true;
                            // Both transfers are paused: their files are on disk.
                            let _ = paused_unfinished_tx.send(unfinished_files(&cache));
                            let _ = second_paused_tx.send(done);
                            // Released by the test dropping the sender, or by the timeout.
                            let _ = release_second_rx.recv_timeout(RACE_STEP_TIMEOUT);
                        }
                    },
                    &|| abort.load(Ordering::SeqCst) || cancel_second.load(Ordering::SeqCst),
                );
                let _ = second_done_tx.send(result.map_err(|e| format!("{e:#}")));
            });
        }

        let (first_result, second_paused_at) = first_done_rx
            .recv_timeout(RACE_STEP_TIMEOUT)
            .expect("the first transfer did not finish");
        cancel_second.store(true, Ordering::SeqCst);
        guard.release_second.take();
        let second_result = second_done_rx
            .recv_timeout(RACE_STEP_TIMEOUT)
            .expect("the second transfer did not finish");

        let blob = cache
            .path()
            .join(repo_directory_name(REPO))
            .join("blobs")
            .join(&etag);
        let on_disk = fs::read(&blob).ok();
        let paused_unfinished = paused_unfinished_rx
            .recv_timeout(RACE_STEP_TIMEOUT)
            .expect("the second transfer never listed the unfinished files");
        let left_unfinished = unfinished_files(cache.path());

        let requests_before = hub.requests().len();
        let again = download_race_file(&hub.endpoint, cache.path(), &mut |_, _, _| {}, &|| false);
        let follow_up_requests = hub.requests()[requests_before..].to_vec();
        let published = again
            .as_ref()
            .ok()
            .and_then(|snapshot| fs::read(snapshot.join(RACE_FILE)).ok());

        let report = format!(
            "etag {etag}; first paused at {first_paused_at}, second paused at {second_paused_at:?}; \
             first returned {first_result:?}; second returned {second_result:?}; \
             blob after both: {}; follow-up returned {:?} after {follow_up_requests:?}; \
             follow-up published: {}",
            describe_blob(on_disk.as_deref(), &body),
            again.as_ref().map_err(|e| format!("{e:#}")),
            describe_blob(published.as_deref(), &body),
        );
        assert!(
            second_paused_at.is_some(),
            "the second transfer never wrote 10% while the first was paused: {report}"
        );
        if let Some(bytes) = &on_disk {
            assert_eq!(sha256_hex(bytes), etag, "{report}");
        }
        assert_eq!(
            published.as_deref().map(sha256_hex),
            Some(etag.clone()),
            "{report}"
        );
        // While both were paused each had a file of its own; the cancelled
        // second transfer removed its own and the first published its own.
        assert_eq!(
            paused_unfinished.len(),
            2,
            "unfinished while both were paused: {paused_unfinished:?}"
        );
        assert!(
            left_unfinished.is_empty(),
            "unfinished after the cancelled transfer: {left_unfinished:?}"
        );
    }

    /// Two downloads of one LFS file into one cache that both run to the end:
    /// the second starts while the first has 70% on disk, the first publishes
    /// while the second is paused at 10%, then the second finishes. Both
    /// succeed, the blob hashes to its etag and no unfinished file is left.
    #[test]
    fn concurrent_downloads_of_one_blob_that_both_finish_publish_the_etag_bytes() {
        let body = race_body();
        let served = Served::lfs(&body);
        let etag = served.etag.clone();
        let hub = MockHub::start(COMMIT, HashMap::from([(RACE_FILE, served)]));
        let cache = TempDir::new().unwrap();

        let abort = Arc::new(AtomicBool::new(false));
        let (first_paused_tx, first_paused_rx) = mpsc::channel::<u64>();
        let (second_paused_tx, second_paused_rx) = mpsc::channel::<u64>();
        let (release_second_tx, release_second_rx) = mpsc::channel::<()>();
        let (first_done_tx, first_done_rx) = mpsc::channel();
        let (second_done_tx, second_done_rx) = mpsc::channel();
        let mut guard = ReleaseOnDrop {
            abort: Arc::clone(&abort),
            second_paused: Some(second_paused_tx),
            release_second: Some(release_second_tx),
        };

        {
            let (endpoint, cache, abort) = (
                hub.endpoint.clone(),
                cache.path().to_path_buf(),
                Arc::clone(&abort),
            );
            std::thread::spawn(move || {
                let mut paused = false;
                let mut second_paused_at = None;
                let result = download_race_file(
                    &endpoint,
                    &cache,
                    &mut |_, done, _| {
                        if !paused && done >= RACE_FIRST_PAUSE {
                            paused = true;
                            let _ = first_paused_tx.send(done);
                            second_paused_at =
                                second_paused_rx.recv_timeout(RACE_STEP_TIMEOUT).ok();
                        }
                    },
                    &|| abort.load(Ordering::SeqCst),
                );
                let _ =
                    first_done_tx.send((result.map_err(|e| format!("{e:#}")), second_paused_at));
            });
        }
        first_paused_rx
            .recv_timeout(RACE_STEP_TIMEOUT)
            .expect("the first transfer never had 70% of the body on disk");

        {
            let (endpoint, cache, abort) = (
                hub.endpoint.clone(),
                cache.path().to_path_buf(),
                Arc::clone(&abort),
            );
            let second_paused_tx = guard.second_paused.take().unwrap();
            std::thread::spawn(move || {
                let mut paused = false;
                let result = download_race_file(
                    &endpoint,
                    &cache,
                    &mut |_, done, _| {
                        if !paused && done >= RACE_SECOND_PAUSE {
                            paused = true;
                            let _ = second_paused_tx.send(done);
                            // Released by the test dropping the sender, or by the timeout.
                            let _ = release_second_rx.recv_timeout(RACE_STEP_TIMEOUT);
                        }
                    },
                    &|| abort.load(Ordering::SeqCst),
                );
                let _ = second_done_tx.send(result.map_err(|e| format!("{e:#}")));
            });
        }

        let (first_result, second_paused_at) = first_done_rx
            .recv_timeout(RACE_STEP_TIMEOUT)
            .expect("the first transfer did not finish");
        // The first has published; the second's file must still be its own.
        let after_first = unfinished_files(cache.path());
        guard.release_second.take();
        let second_result = second_done_rx
            .recv_timeout(RACE_STEP_TIMEOUT)
            .expect("the second transfer did not finish");

        let report = format!(
            "first returned {first_result:?}; second returned {second_result:?}; \
             second paused at {second_paused_at:?}; unfinished after the first: {after_first:?}"
        );
        assert!(second_paused_at.is_some(), "{report}");
        assert!(first_result.is_ok(), "{report}");
        assert!(second_result.is_ok(), "{report}");
        assert_eq!(after_first.len(), 1, "{report}");
        let blob = cache
            .path()
            .join(repo_directory_name(REPO))
            .join("blobs")
            .join(&etag);
        assert_eq!(sha256_hex(&fs::read(&blob).unwrap()), etag, "{report}");
        assert!(
            unfinished_files(cache.path()).is_empty(),
            "{:?}",
            unfinished_files(cache.path())
        );
    }

    /// The same two downloads one after the other keep a blob that hashes to
    /// its etag.
    #[test]
    fn sequential_downloads_of_one_blob_keep_bytes_that_match_the_etag() {
        let body = race_body();
        let served = Served::lfs(&body);
        let etag = served.etag.clone();
        let hub = MockHub::start(COMMIT, HashMap::from([(RACE_FILE, served)]));
        let cache = TempDir::new().unwrap();

        let first =
            download_race_file(&hub.endpoint, cache.path(), &mut |_, _, _| {}, &|| false).unwrap();
        let second =
            download_race_file(&hub.endpoint, cache.path(), &mut |_, _, _| {}, &|| false).unwrap();

        assert_eq!(first, second);
        let blob = cache
            .path()
            .join(repo_directory_name(REPO))
            .join("blobs")
            .join(&etag);
        let on_disk = fs::read(&blob).unwrap();
        assert_eq!(sha256_hex(&on_disk), etag);
        assert_eq!(fs::read(first.join(RACE_FILE)).unwrap(), body);
    }
}
