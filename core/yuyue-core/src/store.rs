//! The library database: an operation log that devices exchange to stay in step, with no
//! server in between.
//!
//! All state is a set of registers, one per (entity, field): `book/<id>` · `title`,
//! `progress/<book>/<device>` · `position`, `settings/reader` · `fontSize`. Every write is an
//! operation stamped with a hybrid logical clock; for each register the operation with the
//! highest stamp wins, whatever order operations arrive in. So any two devices that have seen
//! the same operations hold the same state.
//!
//! Only the winning operation of each register is kept: the log stays as small as the state,
//! however often reading progress is saved. Which operations a device has seen is tracked per
//! origin device (`clock`), so a sync sends only what the other side is missing.

use std::collections::BTreeMap;
use std::ops::Deref;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use rusqlite::{Connection, OpenFlags, OptionalExtension, params};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::error::{CoreError, Result};

#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Op {
    /// The device that made the change, and its sequence number there.
    pub device: String,
    pub seq: u64,
    /// Hybrid logical clock: `{ms:013x}.{counter:04x}.{device}`. Fixed widths, so stamps
    /// compare as strings; the device makes them unique.
    pub hlc: String,
    pub entity: String,
    pub field: String,
    pub value: Value,
}

/// Seen operations: origin device → highest sequence number.
pub type Version = BTreeMap<String, u64>;

/// What one device sends another: everything the other hasn't seen.
#[derive(Serialize, Deserialize, Clone, Debug, PartialEq)]
pub struct Batch {
    /// The receiver's version the batch was made for.
    pub since: Version,
    /// The sender's version: after importing, the receiver has seen this much too.
    pub version: Version,
    pub ops: Vec<Op>,
}

/// Read-only view over a SQLite library connection. Shared by `Store` (via `Deref`) and
/// concurrent WAL read-only connections checked out from `ReadPool`.
pub struct StoreReader {
    conn: Connection,
}

pub(crate) struct ReadPool {
    path: PathBuf,
    idle: Mutex<Vec<StoreReader>>,
}

pub(crate) struct PooledReader<'a> {
    pool: &'a ReadPool,
    reader: Option<StoreReader>,
}

impl ReadPool {
    pub(crate) fn new(path: PathBuf) -> Self {
        Self { path, idle: Mutex::new(Vec::new()) }
    }

    pub(crate) fn checkout(&self) -> Result<PooledReader<'_>> {
        let existing = {
            let mut idle = self.idle.lock().unwrap_or_else(|e| e.into_inner());
            idle.pop()
        };
        let reader = match existing {
            Some(r) => r,
            None => StoreReader::open_readonly(&self.path)?,
        };
        Ok(PooledReader { pool: self, reader: Some(reader) })
    }
}

impl Deref for PooledReader<'_> {
    type Target = StoreReader;
    fn deref(&self) -> &Self::Target {
        self.reader.as_ref().expect("PooledReader active until drop")
    }
}

impl Drop for PooledReader<'_> {
    fn drop(&mut self) {
        if let Some(reader) = self.reader.take() {
            let mut idle = self.pool.idle.lock().unwrap_or_else(|e| e.into_inner());
            if idle.len() < 4 {
                idle.push(reader);
            }
        }
    }
}

pub struct Store {
    reader: StoreReader,
    device: String,
    /// The last stamp issued or seen: (milliseconds, counter).
    last: (u64, u32),
    now: Box<dyn Fn() -> u64 + Send>,
    rules_gen: Arc<AtomicU64>,
    color_rules_gen: Arc<AtomicU64>,
    script_gen: Arc<AtomicU64>,
    mark_index_epoch: Arc<AtomicU64>,
}

impl Deref for Store {
    type Target = StoreReader;
    fn deref(&self) -> &Self::Target {
        &self.reader
    }
}

pub(crate) const MARK_INDEX_READY_STATE: &str = "ready:v1";

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS ops (
    device TEXT NOT NULL, seq INTEGER NOT NULL, hlc TEXT NOT NULL,
    entity TEXT NOT NULL, field TEXT NOT NULL, value TEXT NOT NULL,
    PRIMARY KEY (device, seq));
CREATE INDEX IF NOT EXISTS ops_register ON ops (entity, field);
CREATE INDEX IF NOT EXISTS ops_hlc ON ops (hlc);
CREATE TABLE IF NOT EXISTS registers (
    entity TEXT NOT NULL, field TEXT NOT NULL, value TEXT NOT NULL, hlc TEXT NOT NULL,
    PRIMARY KEY (entity, field));
CREATE TABLE IF NOT EXISTS clock (device TEXT PRIMARY KEY, seq INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS conflicts (
    entity TEXT NOT NULL, field TEXT NOT NULL,
    a_value TEXT NOT NULL, a_hlc TEXT NOT NULL, b_value TEXT NOT NULL, b_hlc TEXT NOT NULL,
    PRIMARY KEY (entity, field));
CREATE TABLE IF NOT EXISTS local_kv (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS mark_index (
    book_id TEXT NOT NULL,
    mark_id TEXT NOT NULL,
    book_title TEXT NOT NULL DEFAULT '',
    book_authors_json TEXT NOT NULL DEFAULT '[]',
    section INTEGER NOT NULL,
    chapter_title TEXT NOT NULL DEFAULT '',
    start_sentence INTEGER NOT NULL,
    start_offset INTEGER NOT NULL,
    end_sentence INTEGER NOT NULL,
    end_offset INTEGER NOT NULL,
    text TEXT NOT NULL DEFAULT '',
    note TEXT,
    style TEXT NOT NULL DEFAULT 'yellow',
    at INTEGER NOT NULL DEFAULT 0,
    heard INTEGER NOT NULL DEFAULT 0,
    search_text TEXT NOT NULL DEFAULT '',
    PRIMARY KEY (book_id, mark_id));
CREATE INDEX IF NOT EXISTS mark_index_at ON mark_index (at DESC, book_id, mark_id);
CREATE INDEX IF NOT EXISTS mark_index_book_pos ON mark_index (book_id, section, start_sentence, start_offset, at);
CREATE INDEX IF NOT EXISTS mark_index_style ON mark_index (style, at DESC);
";

/// Two values of one register written on two devices, neither knowing of the other. The newer
/// one is the register's value; both are kept here until someone chooses. This device's own
/// record, never synced.
#[derive(Clone, Debug, PartialEq)]
pub struct Conflict {
    pub entity: String,
    pub field: String,
    /// The older and the newer, each with its stamp.
    pub older: (Value, String),
    pub newer: (Value, String),
}

/// Registers whose clashes are worth asking about: a thought written on a highlight is the
/// person's own words, and losing one silently would be losing them. The rest (where you are,
/// a colour, a setting) just take the newer.
fn watched(entity: &str, field: &str) -> bool {
    entity.starts_with("mark/") && field == "note"
}

fn wall_clock() -> u64 {
    std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map(|d| d.as_millis() as u64).unwrap_or(0)
}

fn new_device_id() -> String {
    let n = getrandom::u64().unwrap_or_else(|_| wall_clock() ^ (std::process::id() as u64) << 32);
    format!("{n:016x}")
}

const MAX_HLC_MS: u64 = (1u64 << 52) - 1;

fn parse_hlc(hlc: &str) -> Option<(u64, u32)> {
    let mut parts = hlc.split('.');
    let ms = u64::from_str_radix(parts.next()?, 16).ok()?;
    let counter = u32::from_str_radix(parts.next()?, 16).ok()?;
    Some((ms, counter))
}

/// Validates a canonical HLC stamp `{ms:013x}.{counter:04x}.{device}` (strict fixed-width
/// lowercase hex so UTF-8 string comparison is order-isomorphic to `(ms, counter, device)`).
pub(crate) fn is_canonical_hlc(hlc: &str, expected_device: &str) -> bool {
    parse_canonical_hlc(hlc, expected_device).is_some()
}

fn parse_canonical_hlc(hlc: &str, expected_device: &str) -> Option<(u64, u32)> {
    if expected_device.is_empty() {
        return None;
    }
    let (ms_s, rest) = hlc.split_once('.')?;
    let (cnt_s, dev_s) = rest.split_once('.')?;
    if ms_s.len() != 13
        || cnt_s.len() != 4
        || dev_s != expected_device
        || !ms_s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
        || !cnt_s.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
    {
        return None;
    }
    let ms = u64::from_str_radix(ms_s, 16).ok()?;
    let counter = u32::from_str_radix(cnt_s, 16).ok()?;
    Some((ms, counter))
}

/// Exact UTF-8 exclusive upper bound for prefix range queries (`key >= prefix AND key < upper`).
///
/// Theorem: For any valid UTF-8 string `s`, `s.starts_with(prefix)` holds iff
/// `prefix <= s` and (when `Some(upper)` is returned) `s < upper` in UTF-8 byte order
/// (SQLite `BINARY` collation), covering the entire Unicode range `U+0000..=U+10FFFF`
/// including supplementary emoji and CJK Extension B–G characters.
pub(crate) fn prefix_upper(prefix: &str) -> Option<String> {
    let trimmed = prefix.trim_end_matches('\u{10FFFF}');
    let last = trimmed.chars().next_back()?;
    let next_u32 = match last as u32 + 1 {
        0xD800 => 0xE000,
        v => v,
    };
    let next = char::from_u32(next_u32)?;
    let mut out = String::with_capacity(trimmed.len() + 4);
    out.push_str(&trimmed[..trimmed.len() - last.len_utf8()]);
    out.push(next);
    Some(out)
}

impl StoreReader {
    fn open_readonly(path: &Path) -> Result<Self> {
        let conn = Connection::open_with_flags(
            path,
            OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )?;
        conn.pragma_update(None, "query_only", "ON")?;
        conn.pragma_update(None, "busy_timeout", 5_000i64)?;
        conn.pragma_update(None, "cache_size", -8_192i64)?;
        conn.pragma_update(None, "temp_store", "MEMORY")?;
        let _ = conn.pragma_update(None, "mmap_size", 67_108_864i64);
        Ok(Self { conn })
    }
}

impl Store {
    pub fn open(path: &Path) -> Result<Store> {
        let conn = Connection::open(path)?;
        conn.pragma_update(None, "journal_mode", "WAL")?;
        conn.pragma_update(None, "synchronous", "NORMAL")?;
        conn.pragma_update(None, "busy_timeout", 5_000i64)?;
        conn.pragma_update(None, "cache_size", -16_384i64)?;
        conn.pragma_update(None, "temp_store", "MEMORY")?;
        let _ = conn.pragma_update(None, "mmap_size", 67_108_864i64);
        Store::init(conn, None, Box::new(wall_clock))
    }

    /// An in-memory store with a fixed device id and clock, for tests and simulations.
    pub fn in_memory(device: &str, now: Box<dyn Fn() -> u64 + Send>) -> Result<Store> {
        Store::init(Connection::open_in_memory()?, Some(device), now)
    }

    fn init(conn: Connection, device: Option<&str>, now: Box<dyn Fn() -> u64 + Send>) -> Result<Store> {
        conn.execute_batch(SCHEMA)?;
        let meta = |key: &str| -> Result<Option<String>> {
            Ok(conn.query_row("SELECT value FROM meta WHERE key = ?1", [key], |r| r.get(0)).optional()?)
        };
        let device = match meta("device")? {
            Some(d) => d,
            None => {
                let d = device.map(str::to_string).unwrap_or_else(new_device_id);
                conn.execute("INSERT INTO meta (key, value) VALUES ('device', ?1)", [&d])?;
                d
            }
        };
        let last = meta("hlc")?.as_deref().and_then(parse_hlc).unwrap_or((0, 0));
        let mark_index_epoch = meta("mark_index_epoch")?.and_then(|s| s.parse::<u64>().ok()).unwrap_or(0);
        Ok(Store {
            reader: StoreReader { conn },
            device,
            last,
            now,
            rules_gen: Arc::new(AtomicU64::new(1)),
            color_rules_gen: Arc::new(AtomicU64::new(1)),
            script_gen: Arc::new(AtomicU64::new(1)),
            mark_index_epoch: Arc::new(AtomicU64::new(mark_index_epoch)),
        })
    }

    pub fn device(&self) -> &str {
        &self.device
    }

    pub(crate) fn rules_gen_atomic(&self) -> Arc<AtomicU64> {
        Arc::clone(&self.rules_gen)
    }

    pub(crate) fn color_rules_gen_atomic(&self) -> Arc<AtomicU64> {
        Arc::clone(&self.color_rules_gen)
    }

    pub(crate) fn script_gen_atomic(&self) -> Arc<AtomicU64> {
        Arc::clone(&self.script_gen)
    }

    pub(crate) fn mark_index_epoch_atomic(&self) -> Arc<AtomicU64> {
        Arc::clone(&self.mark_index_epoch)
    }
}

impl Drop for Store {
    fn drop(&mut self) {
        // Flush and truncate WAL on clean shutdown so portable moves and library migrations copy a
        // self-contained `library.db` without dangling WAL frames.
        let _ = self.reader.conn.pragma_update(None, "wal_checkpoint", "TRUNCATE");
    }
}

impl Store {
    pub(crate) fn conn_mut(&mut self) -> &mut Connection {
        &mut self.reader.conn
    }

    pub(crate) fn mark_index_epoch(&self) -> u64 {
        self.mark_index_epoch.load(Ordering::Acquire)
    }

    /// Sets one field.
    pub fn set(&mut self, entity: &str, field: &str, value: Value) -> Result<()> {
        self.set_fields(entity, &[(field, value)])
    }

    /// Sets several fields of one entity together.
    pub fn set_fields(&mut self, entity: &str, fields: &[(&str, Value)]) -> Result<()> {
        let writes: Vec<(&str, &str, Value)> = fields.iter().map(|(f, v)| (entity, *f, v.clone())).collect();
        self.set_many(&writes)
    }

    /// Sets fields of any entities, all in one transaction: (entity, field, value).
    pub fn set_many(&mut self, writes: &[(&str, &str, Value)]) -> Result<()> {
        self.set_many_then(writes, |_| Ok(()))
    }

    /// Sets fields of any entities and runs `after` in the same SQLite transaction before committing.
    pub(crate) fn set_many_then<F>(&mut self, writes: &[(&str, &str, Value)], after: F) -> Result<()>
    where
        F: FnOnce(&rusqlite::Transaction<'_>) -> Result<()>,
    {
        let tx = self.reader.conn.transaction()?;
        let mut seq: u64 = tx
            .prepare_cached("SELECT seq FROM clock WHERE device = ?1")?
            .query_row([&self.device], |r| r.get::<_, i64>(0))
            .optional()?
            .unwrap_or(0) as u64;
        let mut last = self.last;
        let mut gens = GenDelta::default();
        for (entity, field, value) in writes {
            seq += 1;
            last = tick(last, (self.now)());
            let op = Op {
                device: self.device.clone(),
                seq,
                hlc: stamp(last, &self.device),
                entity: entity.to_string(),
                field: field.to_string(),
                value: value.clone(),
            };
            if apply(&tx, &op, true)? {
                gens.record(&op.entity, &op.field);
            }
            // Writing it here, after seeing both, settles it.
            tx.prepare_cached("DELETE FROM conflicts WHERE entity = ?1 AND field = ?2")?
                .execute(params![op.entity, op.field])?;
        }
        tx.prepare_cached("INSERT OR REPLACE INTO meta (key, value) VALUES ('hlc', ?1)")?
            .execute([stamp(last, &self.device)])?;
        let cur_mark_epoch = self.mark_index_epoch.load(Ordering::Relaxed);
        let next_mark_epoch = if gens.mark_index { cur_mark_epoch.wrapping_add(1) } else { cur_mark_epoch };
        if gens.mark_index {
            tx.prepare_cached("INSERT OR REPLACE INTO meta (key, value) VALUES ('mark_index_epoch', ?1)")?
                .execute([next_mark_epoch.to_string()])?;
        }
        after(&tx)?;
        tx.commit()?;
        self.last = last;
        if gens.rules {
            self.rules_gen.fetch_add(1, Ordering::Release);
        }
        if gens.color_rules {
            self.color_rules_gen.fetch_add(1, Ordering::Release);
        }
        if gens.script {
            self.script_gen.fetch_add(1, Ordering::Release);
        }
        if gens.mark_index {
            self.mark_index_epoch.store(next_mark_epoch, Ordering::Release);
        }
        Ok(())
    }

    /// Writes a strictly device-local JSON value (never participates in CRDT sync).
    pub fn local_set(&mut self, key: &str, value: &Value) -> Result<()> {
        let json_str = serde_json::to_string(value)?;
        self.local_set_raw(key, &json_str)
    }

    /// Writes a pre-serialized strictly device-local JSON string without re-encoding under lock.
    pub fn local_set_raw(&mut self, key: &str, raw_json: &str) -> Result<()> {
        self.reader
            .conn
            .prepare_cached("INSERT OR REPLACE INTO local_kv (key, value) VALUES (?1, ?2)")?
            .execute(params![key, raw_json])?;
        Ok(())
    }

    /// Deletes a single strictly device-local key.
    pub fn local_delete(&mut self, key: &str) -> Result<()> {
        self.reader.conn.execute("DELETE FROM local_kv WHERE key = ?1", [key])?;
        Ok(())
    }

    /// Deletes all strictly device-local keys starting with `prefix`.
    pub fn local_delete_prefix(&mut self, prefix: &str) -> Result<()> {
        if let Some(upper) = prefix_upper(prefix) {
            self.reader.conn.execute("DELETE FROM local_kv WHERE key >= ?1 AND key < ?2", params![prefix, upper])?;
        } else {
            self.reader.conn.execute("DELETE FROM local_kv WHERE key >= ?1", params![prefix])?;
        }
        Ok(())
    }

    /// Applies another device's batch. Returns how many operations changed a value.
    pub fn import(&mut self, batch: &Batch) -> Result<usize> {
        let tx = self.reader.conn.transaction()?;
        // Check causal precondition BEFORE applying ops so an out-of-order delta batch whose
        // `since` hasn't been seen yet never advances our vector clock past missing earlier ops.
        let pre_mine = version_of(&tx)?;
        let causal_ok = batch.since.iter().all(|(d, s)| pre_mine.get(d).copied().unwrap_or(0) >= *s);
        let mut applied = 0;
        let mut last = self.last;
        let mut gens = GenDelta::default();
        let now = (self.now)();
        for op in &batch.ops {
            let Some(remote) = parse_canonical_hlc(&op.hlc, &op.device) else {
                return Err(CoreError::Invalid { detail: format!("bad clock stamp {} for {}", op.hlc, op.device) });
            };
            last = receive(last, remote, now);
            if watched(&op.entity, &op.field) {
                note_conflict(&tx, op, &batch.version)?;
            }
            if apply(&tx, op, causal_ok)? {
                applied += 1;
                gens.record(&op.entity, &op.field);
            }
        }
        // The batch held every operation the sender had beyond `since`, except ones that lost
        // to a newer value; if this store had ALREADY seen at least `since` before this import,
        // it has now seen all the sender has.
        if causal_ok {
            for (device, seq) in &batch.version {
                bump_clock(&tx, device, *seq)?;
            }
        }
        tx.prepare_cached("INSERT OR REPLACE INTO meta (key, value) VALUES ('hlc', ?1)")?
            .execute([stamp(last, &self.device)])?;
        let cur_mark_epoch = self.mark_index_epoch.load(Ordering::Relaxed);
        let next_mark_epoch = if gens.mark_index { cur_mark_epoch.wrapping_add(1) } else { cur_mark_epoch };
        if gens.mark_index {
            tx.prepare_cached("INSERT OR REPLACE INTO meta (key, value) VALUES ('mark_index_epoch', ?1)")?
                .execute([next_mark_epoch.to_string()])?;
        }
        tx.commit()?;
        self.last = last;
        if gens.rules {
            self.rules_gen.fetch_add(1, Ordering::Release);
        }
        if gens.color_rules {
            self.color_rules_gen.fetch_add(1, Ordering::Release);
        }
        if gens.script {
            self.script_gen.fetch_add(1, Ordering::Release);
        }
        if gens.mark_index {
            self.mark_index_epoch.store(next_mark_epoch, Ordering::Release);
        }
        Ok(applied)
    }
}

impl StoreReader {
    pub(crate) fn conn(&self) -> &Connection {
        &self.conn
    }

    pub(crate) fn meta_get(&self, key: &str) -> Result<Option<String>> {
        let mut stmt = self.conn.prepare_cached("SELECT value FROM meta WHERE key = ?1")?;
        Ok(stmt.query_row([key], |r| r.get(0)).optional()?)
    }

    pub(crate) fn mark_index_is_ready(&self) -> Result<bool> {
        Ok(self.meta_get("mark_index_state")?.as_deref() == Some(MARK_INDEX_READY_STATE))
    }

    pub fn get(&self, entity: &str, field: &str) -> Result<Option<Value>> {
        let mut stmt = self.conn.prepare_cached("SELECT value FROM registers WHERE entity = ?1 AND field = ?2")?;
        let text: Option<String> = stmt.query_row([entity, field], |r| r.get(0)).optional()?;
        Ok(text.map(|t| serde_json::from_str(&t)).transpose()?)
    }

    /// Reads a strictly device-local JSON value (never participates in CRDT sync).
    pub fn local_get(&self, key: &str) -> Result<Option<Value>> {
        let text = self.local_get_raw(key)?;
        Ok(text.map(|t| serde_json::from_str(&t)).transpose()?)
    }

    /// Reads the raw JSON string for a strictly device-local key without parsing under lock.
    pub fn local_get_raw(&self, key: &str) -> Result<Option<String>> {
        let mut stmt = self.conn.prepare_cached("SELECT value FROM local_kv WHERE key = ?1")?;
        Ok(stmt.query_row([key], |r| r.get(0)).optional()?)
    }

    /// Reads all strictly device-local key/value entries starting with `prefix`.
    pub fn local_prefix(&self, prefix: &str) -> Result<BTreeMap<String, Value>> {
        let mut out = BTreeMap::new();
        let mut collect = |rows: rusqlite::Rows<'_>| -> Result<()> {
            let mut rows = rows;
            while let Some(row) = rows.next()? {
                let k: String = row.get(0)?;
                let v: String = row.get(1)?;
                if let Ok(parsed) = serde_json::from_str(&v) {
                    out.insert(k, parsed);
                }
            }
            Ok(())
        };
        if let Some(upper) = prefix_upper(prefix) {
            let mut stmt = self.conn.prepare_cached(
                "SELECT key, value FROM local_kv WHERE key >= ?1 AND key < ?2 ORDER BY key",
            )?;
            collect(stmt.query(params![prefix, upper])?)?;
        } else {
            let mut stmt = self.conn.prepare_cached(
                "SELECT key, value FROM local_kv WHERE key >= ?1 ORDER BY key",
            )?;
            collect(stmt.query(params![prefix])?)?;
        }
        Ok(out)
    }

    /// The stamp of a register's current value.
    pub fn stamp_of(&self, entity: &str, field: &str) -> Result<Option<String>> {
        let mut stmt = self.conn.prepare_cached("SELECT hlc FROM registers WHERE entity = ?1 AND field = ?2")?;
        Ok(stmt.query_row([entity, field], |r| r.get(0)).optional()?)
    }

    /// The newest stamp among an entity's registers: changes whenever any of them does, here or
    /// by sync.
    pub fn last_stamp(&self, entity: &str) -> Result<Option<String>> {
        let mut stmt = self.conn.prepare_cached("SELECT max(hlc) FROM registers WHERE entity = ?1")?;
        Ok(stmt.query_row([entity], |r| r.get(0))?)
    }

    /// Scans all winning operations in `ops` without parsing JSON values, yielding
    /// `(device, seq, hlc, entity, field, raw_value)` directly from SQLite row buffers.
    pub(crate) fn visit_all_raw_ops(
        &self,
        mut visit: impl FnMut(&str, u64, &str, &str, &str, &str),
    ) -> Result<()> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT device, seq, hlc, entity, field, value FROM ops",
        )?;
        let mut rows = stmt.query([])?;
        while let Some(row) = rows.next()? {
            let device = row.get_ref(0)?.as_str().map_err(rusqlite::Error::from)?;
            let seq = row.get_ref(1)?.as_i64().map_err(rusqlite::Error::from)? as u64;
            let hlc = row.get_ref(2)?.as_str().map_err(rusqlite::Error::from)?;
            let entity = row.get_ref(3)?.as_str().map_err(rusqlite::Error::from)?;
            let field = row.get_ref(4)?.as_str().map_err(rusqlite::Error::from)?;
            let value_raw = row.get_ref(5)?.as_str().map_err(rusqlite::Error::from)?;
            visit(device, seq, hlc, entity, field, value_raw);
        }
        Ok(())
    }

    /// Scans registers under `prefix`, yielding `(entity, field, parsed_value, hlc)` in entity order
    /// without extra `stamp_of` queries.
    pub(crate) fn visit_prefix_rows(
        &self,
        prefix: &str,
        mut visit: impl FnMut(&str, &str, Value, &str),
    ) -> Result<()> {
        let mut drain = |mut rows: rusqlite::Rows<'_>| -> Result<()> {
            while let Some(row) = rows.next()? {
                let entity = row.get_ref(0)?.as_str().map_err(rusqlite::Error::from)?;
                let field = row.get_ref(1)?.as_str().map_err(rusqlite::Error::from)?;
                let value_raw = row.get_ref(2)?.as_str().map_err(rusqlite::Error::from)?;
                let hlc = row.get_ref(3)?.as_str().map_err(rusqlite::Error::from)?;
                visit(entity, field, serde_json::from_str(value_raw)?, hlc);
            }
            Ok(())
        };
        if let Some(upper) = prefix_upper(prefix) {
            let mut stmt = self.conn.prepare_cached(
                "SELECT entity, field, value, hlc FROM registers WHERE entity >= ?1 AND entity < ?2 ORDER BY entity",
            )?;
            drain(stmt.query([prefix, upper.as_str()])?)
        } else {
            let mut stmt = self.conn.prepare_cached(
                "SELECT entity, field, value, hlc FROM registers WHERE entity >= ?1 ORDER BY entity",
            )?;
            drain(stmt.query([prefix])?)
        }
    }

    /// Scans only two named fields under `prefix`, avoiding reading large unrelated fields.
    pub(crate) fn visit_prefix_two_fields(
        &self,
        prefix: &str,
        field_a: &str,
        field_b: &str,
        mut visit: impl FnMut(&str, &str, Value),
    ) -> Result<()> {
        let mut drain = |mut rows: rusqlite::Rows<'_>| -> Result<()> {
            while let Some(row) = rows.next()? {
                let entity = row.get_ref(0)?.as_str().map_err(rusqlite::Error::from)?;
                let field = row.get_ref(1)?.as_str().map_err(rusqlite::Error::from)?;
                let value_raw = row.get_ref(2)?.as_str().map_err(rusqlite::Error::from)?;
                visit(entity, field, serde_json::from_str(value_raw)?);
            }
            Ok(())
        };
        if let Some(upper) = prefix_upper(prefix) {
            let mut stmt = self.conn.prepare_cached(
                "SELECT entity, field, value FROM registers WHERE entity >= ?1 AND entity < ?2 AND (field = ?3 OR field = ?4) ORDER BY entity",
            )?;
            drain(stmt.query(params![prefix, upper, field_a, field_b])?)
        } else {
            let mut stmt = self.conn.prepare_cached(
                "SELECT entity, field, value FROM registers WHERE entity >= ?1 AND (field = ?2 OR field = ?3) ORDER BY entity",
            )?;
            drain(stmt.query(params![prefix, field_a, field_b])?)
        }
    }

    pub fn fields(&self, entity: &str) -> Result<BTreeMap<String, Value>> {
        let mut stmt = self.conn.prepare_cached("SELECT field, value FROM registers WHERE entity = ?1")?;
        let rows = stmt.query_map([entity], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?;
        let mut out = BTreeMap::new();
        for row in rows {
            let (field, value) = row?;
            out.insert(field, serde_json::from_str(&value)?);
        }
        Ok(out)
    }

    /// The names of the entities under `prefix` that aren't deleted and have every field of
    /// `required` with a value passing its SQL test (on `value`), without reading them out.
    pub fn live_entities(&self, prefix: &str, required: &[(&str, &str)]) -> Result<Vec<String>> {
        let upper = prefix_upper(prefix);
        let base_idx = if upper.is_some() { 3 } else { 2 };
        let where_clause = if upper.is_some() {
            "entity >= ?1 AND entity < ?2"
        } else {
            "entity >= ?1"
        };
        let having_clause = if required.is_empty() {
            "SUM(field = 'deleted' AND value = 'true') = 0".to_string()
        } else {
            let tests = required
                .iter()
                .enumerate()
                .map(|(i, (_, test))| format!("(field = ?{} AND {test})", i + base_idx))
                .collect::<Vec<_>>()
                .join(" OR ");
            format!("SUM({tests}) = {} AND SUM(field = 'deleted' AND value = 'true') = 0", required.len())
        };
        let mut stmt = self.conn.prepare_cached(&format!(
            "SELECT entity FROM registers WHERE {where_clause} GROUP BY entity HAVING {having_clause}"
        ))?;
        let mut params: Vec<&str> = Vec::with_capacity(required.len() + 2);
        params.push(prefix);
        if let Some(ref u) = upper {
            params.push(u.as_str());
        }
        params.extend(required.iter().map(|(f, _)| *f));
        let rows = stmt.query_map(rusqlite::params_from_iter(params), |r| r.get::<_, String>(0))?;
        Ok(rows.collect::<std::result::Result<_, _>>()?)
    }

    /// Entity names under `prefix` where `field` is JSON `true` — single indexed scan, zero JSON parsing.
    pub(crate) fn entities_with_true(&self, prefix: &str, field: &str) -> Result<Vec<String>> {
        if let Some(upper) = prefix_upper(prefix) {
            let mut stmt = self.conn.prepare_cached(
                "SELECT entity FROM registers WHERE entity >= ?1 AND entity < ?2 AND field = ?3 AND value = 'true'",
            )?;
            let rows = stmt.query_map(params![prefix, upper, field], |r| r.get::<_, String>(0))?;
            Ok(rows.collect::<std::result::Result<_, _>>()?)
        } else {
            let mut stmt = self.conn.prepare_cached(
                "SELECT entity FROM registers WHERE entity >= ?1 AND field = ?2 AND value = 'true'",
            )?;
            let rows = stmt.query_map(params![prefix, field], |r| r.get::<_, String>(0))?;
            Ok(rows.collect::<std::result::Result<_, _>>()?)
        }
    }

    /// All entities whose name starts with `prefix` ("book/"), with their fields.
    pub fn entities(&self, prefix: &str) -> Result<BTreeMap<String, BTreeMap<String, Value>>> {
        let mut out = BTreeMap::new();
        if let Some(upper) = prefix_upper(prefix) {
            self.visit_entities(prefix, &upper, |entity, fields| {
                out.insert(entity, fields);
            })?;
        } else {
            self.visit_entities_from(prefix, |entity, fields| {
                out.insert(entity, fields);
            })?;
        }
        Ok(out)
    }

    /// Reads one entity at a time from the primary key index, in `[lower, ∞)` order.
    fn visit_entities_from(&self, lower: &str, mut visit: impl FnMut(String, BTreeMap<String, Value>)) -> Result<()> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT entity, field, value FROM registers WHERE entity >= ?1 ORDER BY entity",
        )?;
        let mut rows = stmt.query([lower])?;
        let mut entity: Option<String> = None;
        let mut fields = BTreeMap::new();
        while let Some(row) = rows.next()? {
            let name = row.get_ref(0)?.as_str().map_err(rusqlite::Error::from)?;
            if entity.as_deref() != Some(name) && let Some(previous) = entity.replace(name.to_string()) {
                visit(previous, std::mem::take(&mut fields));
            }
            let value = row.get_ref(2)?.as_str().map_err(rusqlite::Error::from)?;
            fields.insert(row.get(1)?, serde_json::from_str(value)?);
        }
        if let Some(last) = entity { visit(last, fields); }
        Ok(())
    }

    /// Reads one entity at a time from the primary key index, in [lower, upper) order.
    pub(crate) fn visit_entities(&self, lower: &str, upper: &str, mut visit: impl FnMut(String, BTreeMap<String, Value>)) -> Result<()> {
        let mut stmt = self.conn.prepare_cached(
            "SELECT entity, field, value FROM registers WHERE entity >= ?1 AND entity < ?2 ORDER BY entity",
        )?;
        let mut rows = stmt.query([lower, upper])?;
        let mut entity: Option<String> = None;
        let mut fields = BTreeMap::new();
        while let Some(row) = rows.next()? {
            let name = row.get_ref(0)?.as_str().map_err(rusqlite::Error::from)?;
            if entity.as_deref() != Some(name) && let Some(previous) = entity.replace(name.to_string()) {
                visit(previous, std::mem::take(&mut fields));
            }
            let value = row.get_ref(2)?.as_str().map_err(rusqlite::Error::from)?;
            fields.insert(row.get(1)?, serde_json::from_str(value)?);
        }
        if let Some(last) = entity { visit(last, fields); }
        Ok(())
    }

    /// Clashes waiting for a choice, oldest first.
    pub fn conflicts(&self) -> Result<Vec<Conflict>> {
        let mut stmt = self.conn.prepare_cached("SELECT entity, field, a_value, a_hlc, b_value, b_hlc FROM conflicts ORDER BY b_hlc")?;
        let rows = stmt.query_map([], |r| {
            Ok((
                r.get::<_, String>(0)?,
                r.get::<_, String>(1)?,
                r.get::<_, String>(2)?,
                r.get::<_, String>(3)?,
                r.get::<_, String>(4)?,
                r.get::<_, String>(5)?,
            ))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (entity, field, a, a_hlc, b, b_hlc) = row?;
            let (a, b) = ((serde_json::from_str(&a)?, a_hlc), (serde_json::from_str(&b)?, b_hlc));
            let (older, newer) = if a.1 < b.1 { (a, b) } else { (b, a) };
            out.push(Conflict { entity, field, older, newer });
        }
        Ok(out)
    }

    pub fn version(&self) -> Result<Version> {
        let mut stmt = self.conn.prepare_cached("SELECT device, seq FROM clock")?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? as u64)))?;
        Ok(rows.collect::<rusqlite::Result<_>>()?)
    }

    /// Everything a device at version `since` hasn't seen.
    pub fn export(&self, since: &Version) -> Result<Batch> {
        let mut dev_stmt = self.conn.prepare_cached("SELECT device, MAX(seq) FROM ops GROUP BY device")?;
        let devices: Vec<(String, u64)> = dev_stmt
            .query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? as u64)))?
            .collect::<rusqlite::Result<_>>()?;
        let mut ops = Vec::new();
        let mut op_stmt = self.conn.prepare_cached(
            "SELECT device, seq, hlc, entity, field, value FROM ops WHERE device = ?1 AND seq > ?2",
        )?;
        for (device, max_seq) in devices {
            let floor = since.get(&device).copied().unwrap_or(0);
            if max_seq <= floor {
                continue;
            }
            let rows = op_stmt.query_map(params![device, floor as i64], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, i64>(1)? as u64,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                    r.get::<_, String>(4)?,
                    r.get::<_, String>(5)?,
                ))
            })?;
            for row in rows {
                let (device, seq, hlc, entity, field, value) = row?;
                ops.push(Op { device, seq, hlc, entity, field, value: serde_json::from_str(&value)? });
            }
        }
        ops.sort_by(|a, b| a.hlc.cmp(&b.hlc));
        Ok(Batch { since: since.clone(), version: self.version()?, ops })
    }
}

/// Before `op` is applied: if the register's value was written where `op`'s device hadn't seen it
/// (`sender` is that device's version) and they differ, both are kept as a clash. If it had seen
/// it, `op` came after and settles any clash there was.
fn note_conflict(conn: &Connection, op: &Op, sender: &Version) -> Result<()> {
    let current: Option<(String, String, String, i64)> = conn
        .query_row(
            "SELECT r.value, r.hlc, o.device, o.seq FROM registers r JOIN ops o ON o.entity = r.entity AND o.field = r.field AND o.hlc = r.hlc
             WHERE r.entity = ?1 AND r.field = ?2",
            params![op.entity, op.field],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )
        .optional()?;
    let Some((value, hlc, device, seq)) = current else { return Ok(()) };
    if hlc == op.hlc {
        return Ok(());
    }
    let seen = sender.get(&device).copied().unwrap_or(0) >= seq as u64;
    if seen {
        if op.hlc > hlc {
            conn.execute("DELETE FROM conflicts WHERE entity = ?1 AND field = ?2", params![op.entity, op.field])?;
        }
        return Ok(());
    }
    let theirs = serde_json::to_string(&op.value)?;
    let blank = |v: &str| {
        v == "null"
            || serde_json::from_str::<Value>(v)
                .ok()
                .and_then(|val| val.as_str().map(|s| s.trim().is_empty()))
                .unwrap_or(false)
    };
    if value == theirs || (blank(&value) && blank(&theirs)) {
        return Ok(());
    }
    // Always store (older, newer) sorted by HLC so `ORDER BY b_hlc` is consistent.
    let (a_val, a_hlc, b_val, b_hlc) = if hlc < op.hlc {
        (value, hlc, theirs, op.hlc.clone())
    } else {
        (theirs, op.hlc.clone(), value, hlc)
    };
    conn.execute(
        "INSERT OR REPLACE INTO conflicts (entity, field, a_value, a_hlc, b_value, b_hlc) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        params![op.entity, op.field, a_val, a_hlc, b_val, b_hlc],
    )?;
    Ok(())
}

fn version_of(conn: &Connection) -> Result<Version> {
    let mut stmt = conn.prepare_cached("SELECT device, seq FROM clock")?;
    let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)? as u64)))?;
    Ok(rows.collect::<rusqlite::Result<_>>()?)
}

fn bump_clock(conn: &Connection, device: &str, seq: u64) -> Result<()> {
    conn.prepare_cached(
        "INSERT INTO clock (device, seq) VALUES (?1, ?2) ON CONFLICT (device) DO UPDATE SET seq = max(seq, excluded.seq)",
    )?
    .execute(params![device, seq as i64])?;
    Ok(())
}

#[derive(Default)]
struct GenDelta {
    rules: bool,
    color_rules: bool,
    script: bool,
    mark_index: bool,
}

impl GenDelta {
    fn record(&mut self, entity: &str, field: &str) {
        if entity.starts_with("rule/") {
            self.rules = true;
        }
        if entity.starts_with("color_rule/") {
            self.color_rules = true;
        }
        if (entity == "settings/script" && field == "default")
            || (entity.starts_with("book/") && matches!(field, "script" | "txtEncoding" | "txtRule"))
        {
            self.script = true;
        }
        if affects_mark_index(entity, field) {
            self.mark_index = true;
        }
    }
}

/// Whether a winning register write can change any row in the local derived `mark_index`.
fn affects_mark_index(entity: &str, field: &str) -> bool {
    if entity.starts_with("mark/") {
        return matches!(
            field,
            "section" | "start" | "end" | "text" | "note" | "style" | "at" | "heard" | "deleted"
        );
    }
    if entity.starts_with("book/") {
        return !matches!(
            field,
            "openedAt" | "startedAt" | "finishedAt" | "status" | "statusAt" | "addedAt" | "deletedAt" | "isbn" | "rating" | "comment" | "manual"
        );
    }
    entity == "settings/script" && field == "default"
}

/// Records an operation and makes it the register's value if its stamp is the highest.
/// Returns whether it won. Operations that lose, or were already seen, are only counted.
fn apply(conn: &Connection, op: &Op, advance_clock: bool) -> Result<bool> {
    if advance_clock {
        bump_clock(conn, &op.device, op.seq)?;
    }
    let value = serde_json::to_string(&op.value)?;
    let won = conn
        .prepare_cached(
            "INSERT INTO registers (entity, field, value, hlc) VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT (entity, field) DO UPDATE SET value = excluded.value, hlc = excluded.hlc
             WHERE excluded.hlc > registers.hlc",
        )?
        .execute(params![op.entity, op.field, value, op.hlc])?
        > 0;
    if won {
        conn.prepare_cached("DELETE FROM ops WHERE entity = ?1 AND field = ?2")?
            .execute(params![op.entity, op.field])?;
        conn.prepare_cached(
            "INSERT OR REPLACE INTO ops (device, seq, hlc, entity, field, value) VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        )?
        .execute(params![op.device, op.seq as i64, op.hlc, op.entity, op.field, value])?;
        if affects_mark_index(&op.entity, &op.field) {
            conn.prepare_cached("INSERT OR REPLACE INTO meta (key, value) VALUES ('mark_index_state', 'dirty')")?
                .execute([])?;
        }
    }
    Ok(won)
}

fn stamp((ms, counter): (u64, u32), device: &str) -> String {
    format!("{:013x}.{:04x}.{device}", ms.min(MAX_HLC_MS), counter.min(0xffff))
}

/// The next stamp for a local change.
fn tick(last: (u64, u32), now: u64) -> (u64, u32) {
    let now = now.min(MAX_HLC_MS);
    if now > last.0 {
        (now, 0)
    } else if last.1 < 0xffff {
        (last.0, last.1 + 1)
    } else if last.0 < MAX_HLC_MS {
        (last.0 + 1, 0)
    } else {
        (MAX_HLC_MS, 0xffff)
    }
}

/// The clock after seeing a remote stamp: never behind anything seen, so a later local change
/// beats every change it could have known about, even when this device's clock is slow.
fn receive(last: (u64, u32), remote: (u64, u32), now: u64) -> (u64, u32) {
    let now = now.min(MAX_HLC_MS);
    let remote = (remote.0.min(MAX_HLC_MS), remote.1.min(0xffff));
    let ms = last.0.max(remote.0).max(now);
    let counter = if ms == last.0 && ms == remote.0 {
        last.1.max(remote.1)
    } else if ms == last.0 {
        last.1
    } else if ms == remote.0 {
        remote.1
    } else {
        0
    };
    (ms, counter)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;
    use std::sync::Arc;
    use std::sync::atomic::{AtomicU64, Ordering};

    fn store(device: &str, clock: &Arc<AtomicU64>) -> Store {
        let c = clock.clone();
        Store::in_memory(device, Box::new(move || c.load(Ordering::SeqCst))).unwrap()
    }

    fn sync(from: &Store, to: &mut Store) {
        let batch = from.export(&to.version().unwrap()).unwrap();
        // Batches travel as JSON between devices.
        let batch: Batch = serde_json::from_str(&serde_json::to_string(&batch).unwrap()).unwrap();
        to.import(&batch).unwrap();
    }

    #[test]
    fn last_writer_wins_and_the_log_stays_small() {
        let clock = Arc::new(AtomicU64::new(1_000));
        let mut a = store("aaaaaaaaaaaaaaaa", &clock);
        a.set_fields("book/1", &[("title", json!("背影")), ("deleted", json!(false))]).unwrap();
        for page in 0..50 {
            a.set("progress/1/aaaaaaaaaaaaaaaa", "position", json!({ "section": 0, "sentence": page })).unwrap();
        }
        assert_eq!(a.get("book/1", "title").unwrap(), Some(json!("背影")));
        assert_eq!(a.get("progress/1/aaaaaaaaaaaaaaaa", "position").unwrap().unwrap()["sentence"], 49);
        let batch = a.export(&Version::new()).unwrap();
        assert_eq!(batch.ops.len(), 3, "one operation per register");
        assert_eq!(batch.version["aaaaaaaaaaaaaaaa"], 52);
        assert_eq!(a.entities("book/").unwrap().len(), 1);
        assert_eq!(a.entities("progress/1/").unwrap().len(), 1);
        assert!(a.entities("progress/2/").unwrap().is_empty());
    }

    #[test]
    fn a_slow_clock_still_wins_after_seeing_newer_changes() {
        let fast = Arc::new(AtomicU64::new(10_000));
        let slow = Arc::new(AtomicU64::new(1_000));
        let mut a = store("aaaaaaaaaaaaaaaa", &fast);
        let mut b = store("bbbbbbbbbbbbbbbb", &slow);
        a.set("settings/reader", "fontSize", json!(18)).unwrap();
        sync(&a, &mut b);
        // b's wall clock is far behind, but b has seen a's change, so b's edit comes after it.
        b.set("settings/reader", "fontSize", json!(20)).unwrap();
        sync(&b, &mut a);
        assert_eq!(a.get("settings/reader", "fontSize").unwrap(), Some(json!(20)));
        assert_eq!(b.get("settings/reader", "fontSize").unwrap(), Some(json!(20)));
    }

    #[test]
    fn importing_twice_changes_nothing() {
        let clock = Arc::new(AtomicU64::new(5));
        let mut a = store("aaaaaaaaaaaaaaaa", &clock);
        let mut b = store("bbbbbbbbbbbbbbbb", &clock);
        a.set("book/1", "title", json!("x")).unwrap();
        let batch = a.export(&Version::new()).unwrap();
        assert_eq!(b.import(&batch).unwrap(), 1);
        assert_eq!(b.import(&batch).unwrap(), 0);
        assert_eq!(b.export(&Version::new()).unwrap().ops, batch.ops);
        let mut forged = batch.clone();
        forged.ops[0].device = "cccccccccccccccc".into();
        assert!(b.import(&forged).is_err());
    }

    #[test]
    fn persists_device_and_clock() {
        let dir = std::env::temp_dir().join(format!("yuyue-store-{}", std::process::id()));
        let _ = std::fs::remove_dir_all(&dir);
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("library.db");
        let (device, stamp) = {
            let mut s = Store::open(&path).unwrap();
            s.set("book/1", "title", json!("x")).unwrap();
            (s.device().to_string(), s.stamp_of("book/1", "title").unwrap().unwrap())
        };
        assert_eq!(device.len(), 16);
        let mut s = Store::open(&path).unwrap();
        assert_eq!(s.device(), device);
        s.set("book/1", "title", json!("y")).unwrap();
        assert!(s.stamp_of("book/1", "title").unwrap().unwrap() > stamp);
        assert_eq!(s.version().unwrap()[&device], 2);
        std::fs::remove_dir_all(&dir).unwrap();
    }

    /// xorshift64*, so the simulation is the same on every run.
    struct Rng(u64);
    impl Rng {
        fn next(&mut self) -> u64 {
            self.0 ^= self.0 >> 12;
            self.0 ^= self.0 << 25;
            self.0 ^= self.0 >> 27;
            self.0.wrapping_mul(0x2545_F491_4F6C_DD1D)
        }
        fn below(&mut self, n: u64) -> u64 {
            self.next() % n
        }
    }

    /// Devices with skewed clocks edit a few registers and sync in random pairs; afterwards
    /// a full exchange leaves every device with the same state, and every register holds the
    /// highest-stamped write anyone made to it.
    #[test]
    fn random_devices_converge() {
        for seed in 1..=20u64 {
            let mut rng = Rng(seed.wrapping_mul(0x9E37_79B9_7F4A_7C15));
            let n = 2 + rng.below(4) as usize;
            let clocks: Vec<Arc<AtomicU64>> = (0..n).map(|_| Arc::new(AtomicU64::new(1_000 + rng.below(5_000)))).collect();
            let mut stores: Vec<Store> = (0..n).map(|i| store(&format!("{:016x}", i + 1), &clocks[i])).collect();
            let mut best: BTreeMap<(String, String), (String, Value)> = BTreeMap::new();
            for step in 0..300 {
                let i = rng.below(n as u64) as usize;
                // Clocks move at their own pace and sometimes jump back (NTP corrections).
                let c = &clocks[i];
                let delta = rng.below(50);
                if rng.below(20) == 0 {
                    c.fetch_sub(delta.min(c.load(Ordering::SeqCst)), Ordering::SeqCst);
                } else {
                    c.fetch_add(delta, Ordering::SeqCst);
                }
                if rng.below(3) == 0 {
                    let j = rng.below(n as u64) as usize;
                    if i != j {
                        let (from, to) = if i < j {
                            let (l, r) = stores.split_at_mut(j);
                            (&l[i], &mut r[0])
                        } else {
                            let (l, r) = stores.split_at_mut(i);
                            (&r[0], &mut l[j])
                        };
                        sync(from, to);
                    }
                    continue;
                }
                let entity = format!("e{}", rng.below(4));
                let field = format!("f{}", rng.below(3));
                let value = json!(format!("{seed}-{step}"));
                stores[i].set(&entity, &field, value.clone()).unwrap();
                let hlc = stores[i].stamp_of(&entity, &field).unwrap().unwrap();
                // A local write always wins on its own device.
                assert_eq!(stores[i].get(&entity, &field).unwrap(), Some(value.clone()));
                let slot = best.entry((entity, field)).or_insert((String::new(), Value::Null));
                if hlc > slot.0 {
                    *slot = (hlc, value);
                }
            }
            // Two rounds of everyone with everyone (a ring would do too).
            for _ in 0..2 {
                for i in 0..n {
                    for j in 0..n {
                        if i == j {
                            continue;
                        }
                        let batch = stores[i].export(&stores[j].version().unwrap()).unwrap();
                        stores[j].import(&batch).unwrap();
                    }
                }
            }
            let state = stores[0].entities("e").unwrap();
            for s in &stores[1..] {
                assert_eq!(s.entities("e").unwrap(), state, "seed {seed}");
                assert_eq!(s.version().unwrap(), stores[0].version().unwrap(), "seed {seed}");
            }
            for ((entity, field), (_, value)) in &best {
                assert_eq!(&state[entity][field], value, "seed {seed} {entity}.{field}");
            }
            // Nothing left to send.
            for i in 0..n {
                for j in 0..n {
                    assert!(stores[i].export(&stores[j].version().unwrap()).unwrap().ops.is_empty(), "seed {seed}");
                }
            }
        }
    }
}
