//! Web seeds (BEP 19) for a torrent whose swarm is empty (an archive.org torrent: its trackers
//! have no peers, its `url-list` names the site's own servers). When a running torrent has had no
//! peer and no byte for a while, its files are fetched over HTTP, four ranges at a time, into the
//! place librqbit writes them; the torrent is then added again with a full recheck, so every piece
//! is read and its SHA-1 checked by librqbit before a byte counts as done. A piece that fails the
//! check is fetched again from peers (or by the next pass), never trusted.
//!
//! The requests go through the session's guarded HTTP client (`tracker_http::Guard`): only
//! addresses on the internet, redirects checked.

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

/// Bytes asked for in one request.
const CHUNK: u64 = 1024 * 1024;
/// Requests in flight at once.
const PARALLEL: usize = 4;
/// Tries of one chunk (each on the next web seed in the torrent's list).
const TRIES: usize = 6;

#[derive(Clone, Debug)]
pub(crate) struct WebFile {
    pub path: Vec<String>,
    pub len: u64,
    pub padding: bool,
}

#[derive(Clone, Debug)]
pub(crate) struct WebInfo {
    pub name: String,
    pub multi: bool,
    pub files: Vec<WebFile>,
    pub seeds: Vec<String>,
}

/// How far a web-seed fetch has come (read by the list through `Torrents::seen`).
pub(crate) struct Progress {
    done: AtomicU64,
    started: Instant,
}

impl Progress {
    pub(crate) fn new() -> Progress {
        Progress {
            done: AtomicU64::new(0),
            started: Instant::now(),
        }
    }
    pub(crate) fn done(&self) -> u64 {
        self.done.load(Ordering::Relaxed)
    }
    /// Bytes/s since it started.
    pub(crate) fn speed(&self) -> f64 {
        let secs = self.started.elapsed().as_secs_f64().max(1.0);
        self.done() as f64 / secs
    }
}

enum B<'a> {
    Int(i64),
    Bytes(&'a [u8]),
    List(Vec<B<'a>>),
    Dict(Vec<(&'a [u8], B<'a>)>),
}

fn parse_b<'a>(b: &'a [u8], i: &mut usize, depth: usize) -> Option<B<'a>> {
    if depth > 32 {
        return None;
    }
    match *b.get(*i)? {
        b'i' => {
            let end = b[*i..].iter().position(|&c| c == b'e')? + *i;
            let n = std::str::from_utf8(&b[*i + 1..end]).ok()?.parse().ok()?;
            *i = end + 1;
            Some(B::Int(n))
        }
        b'l' => {
            *i += 1;
            let mut v = Vec::new();
            while *b.get(*i)? != b'e' {
                v.push(parse_b(b, i, depth + 1)?);
            }
            *i += 1;
            Some(B::List(v))
        }
        b'd' => {
            *i += 1;
            let mut v = Vec::new();
            while *b.get(*i)? != b'e' {
                let key = match parse_b(b, i, depth + 1)? {
                    B::Bytes(k) => k,
                    _ => return None,
                };
                let val = parse_b(b, i, depth + 1)?;
                v.push((key, val));
            }
            *i += 1;
            Some(B::Dict(v))
        }
        b'0'..=b'9' => {
            let colon = b[*i..].iter().position(|&c| c == b':')? + *i;
            let n: usize = std::str::from_utf8(&b[*i..colon]).ok()?.parse().ok()?;
            let start = colon + 1;
            let end = start.checked_add(n)?;
            let s = b.get(start..end)?;
            *i = end;
            Some(B::Bytes(s))
        }
        _ => None,
    }
}

fn dget<'a, 'b>(d: &'b [(&'a [u8], B<'a>)], key: &str) -> Option<&'b B<'a>> {
    d.iter().find(|(k, _)| *k == key.as_bytes()).map(|(_, v)| v)
}

fn text(b: &[u8]) -> String {
    String::from_utf8_lossy(b).into_owned()
}

/// The web seeds and files of a .torrent (None: it names no usable web seed or can't be read).
pub(crate) fn parse(torrent: &[u8]) -> Option<WebInfo> {
    let mut i = 0;
    let root = match parse_b(torrent, &mut i, 0)? {
        B::Dict(d) => d,
        _ => return None,
    };
    let info = match dget(&root, "info")? {
        B::Dict(d) => d,
        _ => return None,
    };
    let name = match dget(info, "name")? {
        B::Bytes(n) => text(n),
        _ => return None,
    };
    let mut files = Vec::new();
    let multi = if let Some(B::List(list)) = dget(info, "files") {
        for f in list {
            let B::Dict(f) = f else { return None };
            let len = match dget(f, "length")? {
                B::Int(n) if *n >= 0 => *n as u64,
                _ => return None,
            };
            let path = match dget(f, "path")? {
                B::List(p) => p
                    .iter()
                    .map(|c| match c {
                        B::Bytes(c) => Some(text(c)),
                        _ => None,
                    })
                    .collect::<Option<Vec<String>>>()?,
                _ => return None,
            };
            let padding = matches!(dget(f, "attr"), Some(B::Bytes(a)) if a.contains(&b'p'));
            files.push(WebFile { path, len, padding });
        }
        true
    } else {
        let len = match dget(info, "length")? {
            B::Int(n) if *n >= 0 => *n as u64,
            _ => return None,
        };
        files.push(WebFile {
            path: vec![name.clone()],
            len,
            padding: false,
        });
        false
    };
    let mut seeds = Vec::new();
    let mut add = |u: &[u8]| {
        let u = text(u);
        if u.starts_with("http://") || u.starts_with("https://") {
            seeds.push(u);
        }
    };
    match dget(&root, "url-list") {
        Some(B::Bytes(u)) => add(u),
        Some(B::List(l)) => {
            for u in l {
                if let B::Bytes(u) = u {
                    add(u);
                }
            }
        }
        _ => {}
    }
    if seeds.is_empty() {
        return None;
    }
    Some(WebInfo {
        name,
        multi,
        files,
        seeds,
    })
}

fn enc(s: &str) -> String {
    let mut out = String::new();
    for &c in s.as_bytes() {
        if c.is_ascii_alphanumeric() || matches!(c, b'-' | b'.' | b'_' | b'~') {
            out.push(c as char);
        } else {
            out.push_str(&format!("%{c:02X}"));
        }
    }
    out
}

/// Where `file` is on web seed `seed` (BEP 19: a single file at the URL itself, or under it when
/// it ends with "/"; a several-file torrent at URL + name + "/" + path).
pub(crate) fn url_for(seed: &str, info: &WebInfo, file: &WebFile) -> String {
    if info.multi {
        let mut u = seed.to_owned();
        if !u.ends_with('/') {
            u.push('/');
        }
        u.push_str(&enc(&info.name));
        for part in &file.path {
            u.push('/');
            u.push_str(&enc(part));
        }
        u
    } else if seed.ends_with('/') {
        format!("{seed}{}", enc(&info.name))
    } else {
        seed.to_owned()
    }
}

fn safe_part(p: &str) -> bool {
    !p.is_empty() && p != "." && p != ".." && !p.contains(['/', '\\', '\0'])
}

struct Job {
    urls: Vec<String>,
    path: PathBuf,
    offset: u64,
    len: u64,
    file_len: u64,
}

#[cfg(unix)]
fn write_at(path: &Path, offset: u64, data: &[u8]) -> std::io::Result<()> {
    use std::os::unix::fs::FileExt;
    let f = std::fs::OpenOptions::new().write(true).open(path)?;
    f.write_all_at(data, offset)
}

#[cfg(windows)]
fn write_at(path: &Path, offset: u64, data: &[u8]) -> std::io::Result<()> {
    use std::os::windows::fs::FileExt;
    let f = std::fs::OpenOptions::new().write(true).open(path)?;
    let mut done = 0usize;
    while done < data.len() {
        let n = f.seek_write(&data[done..], offset + done as u64)?;
        done += n;
    }
    Ok(())
}

async fn one(client: &reqwest::Client, url: &str, job: &Job) -> Result<(), String> {
    let end = job.offset + job.len - 1;
    let resp = client
        .get(url)
        .header(reqwest::header::RANGE, format!("bytes={}-{}", job.offset, end))
        .timeout(Duration::from_secs(90))
        .send()
        .await
        .map_err(|e| e.to_string())?;
    let status = resp.status().as_u16();
    let whole = job.offset == 0 && job.len == job.file_len;
    if status != 206 && !(status == 200 && whole) {
        return Err(format!("web seed answered {status}"));
    }
    let data = resp.bytes().await.map_err(|e| e.to_string())?;
    if data.len() as u64 != job.len {
        return Err(format!("web seed sent {} bytes, wanted {}", data.len(), job.len));
    }
    let path = job.path.clone();
    let offset = job.offset;
    tokio::task::spawn_blocking(move || write_at(&path, offset, &data))
        .await
        .map_err(|e| e.to_string())?
        .map_err(|e| e.to_string())
}

async fn run_job(
    client: reqwest::Client,
    job: Job,
    progress: Arc<Progress>,
    alive: Arc<dyn Fn() -> bool + Send + Sync>,
) -> Result<(), String> {
    let mut last = String::from("no web seed");
    for attempt in 0..TRIES {
        if !alive() {
            return Err("stopped".into());
        }
        let url = &job.urls[attempt % job.urls.len()];
        match one(&client, url, &job).await {
            Ok(()) => {
                progress.done.fetch_add(job.len, Ordering::Relaxed);
                return Ok(());
            }
            Err(e) => {
                last = e;
                tokio::time::sleep(Duration::from_millis(500 * (attempt as u64 + 1))).await;
            }
        }
    }
    Err(last)
}

/// Fetch the chosen files (indexes into the torrent's file list; None: all) into `folder`.
pub(crate) async fn fetch(
    client: &reqwest::Client,
    info: &WebInfo,
    folder: &Path,
    chosen: Option<&[usize]>,
    progress: &Arc<Progress>,
    alive: &Arc<dyn Fn() -> bool + Send + Sync>,
) -> Result<u64, String> {
    let mut jobs = Vec::new();
    let mut total = 0u64;
    for (idx, file) in info.files.iter().enumerate() {
        if file.padding || file.len == 0 {
            continue;
        }
        if chosen.is_some_and(|c| !c.contains(&idx)) {
            continue;
        }
        if !file.path.iter().all(|p| safe_part(p)) {
            return Err("a file name in the torrent isn't safe".into());
        }
        let mut path = folder.to_path_buf();
        for part in &file.path {
            path.push(part);
        }
        if let Some(dir) = path.parent() {
            std::fs::create_dir_all(dir).map_err(|e| e.to_string())?;
        }
        let f = std::fs::OpenOptions::new()
            .write(true)
            .create(true)
            .truncate(false)
            .open(&path)
            .map_err(|e| e.to_string())?;
        if f.metadata().map_err(|e| e.to_string())?.len() != file.len {
            f.set_len(file.len).map_err(|e| e.to_string())?;
        }
        drop(f);
        let urls: Vec<String> = info.seeds.iter().map(|s| url_for(s, info, file)).collect();
        let mut offset = 0;
        while offset < file.len {
            let len = CHUNK.min(file.len - offset);
            jobs.push(Job {
                urls: urls.clone(),
                path: path.clone(),
                offset,
                len,
                file_len: file.len,
            });
            offset += len;
        }
        total += file.len;
    }
    let mut set = tokio::task::JoinSet::new();
    let mut it = jobs.into_iter();
    loop {
        while set.len() < PARALLEL {
            let Some(job) = it.next() else { break };
            set.spawn(run_job(
                client.clone(),
                job,
                progress.clone(),
                alive.clone(),
            ));
        }
        match set.join_next().await {
            Some(Ok(Ok(()))) => {}
            Some(Ok(Err(e))) => {
                set.abort_all();
                return Err(e);
            }
            Some(Err(e)) => {
                set.abort_all();
                return Err(e.to_string());
            }
            None => break,
        }
    }
    Ok(total)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn single_and_multi_urls() {
        let t = b"d8:url-listl24:https://example.com/dir/e4:infod6:lengthi5e4:name5:a b.c12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaaee";
        let info = parse(t).unwrap();
        assert!(!info.multi);
        assert_eq!(
            url_for(&info.seeds[0], &info, &info.files[0]),
            "https://example.com/dir/a%20b.c"
        );
        let m = b"d8:url-list23:https://example.com/dir4:infod5:filesld6:lengthi3e4:pathl3:sub1:xeee4:name4:item12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaaee";
        let info = parse(m).unwrap();
        assert!(info.multi);
        assert_eq!(
            url_for(&info.seeds[0], &info, &info.files[0]),
            "https://example.com/dir/item/sub/x"
        );
    }

    #[test]
    fn no_web_seed_is_none() {
        let t = b"d4:infod6:lengthi5e4:name1:a12:piece lengthi16384e6:pieces20:aaaaaaaaaaaaaaaaaaaaee";
        assert!(parse(t).is_none());
    }
}
