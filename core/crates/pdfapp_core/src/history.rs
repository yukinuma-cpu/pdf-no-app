//! SQLite-backed viewing history. Platform adapters supply normalized document keys
//! and resolve them to authorized files when reopening.

use std::path::Path;

use rusqlite::functions::FunctionFlags;
use rusqlite::{params, Connection, OptionalExtension, Params, TransactionBehavior};

const SCHEMA_VERSION: i64 = 2;
const DAY_MS: i64 = 86_400_000;
const ENTRY_SELECT: &str = "SELECT o.id, d.doc_key, d.display_name, o.opened_ms,
    o.utc_offset_minutes, d.favorite, d.last_known_path_hint
    FROM opens o JOIN documents d ON d.id = o.document_id";
const ENTRY_ORDER: &str = "ORDER BY o.opened_ms DESC, o.id DESC";

const BOOKMARK_NAME_MAX_CHARS: usize = 256;
const BOOKMARK_SELECT: &str = "SELECT b.id, b.doc_key, b.page, b.name, b.created_ms,
    d.display_name FROM bookmarks b LEFT JOIN documents d ON d.doc_key = b.doc_key";
const BOOKMARK_ORDER: &str = "ORDER BY b.created_ms DESC, b.id DESC";

pub type OpenId = i64;

#[derive(Debug, thiserror::Error)]
pub enum HistoryError {
    #[error("history database: {0}")]
    Database(#[from] rusqlite::Error),
    #[error("unsupported history schema version {0}")]
    UnsupportedSchema(i64),
    #[error("bookmark page must be at least 1")]
    InvalidBookmarkPage,
    #[error("bookmark document key must not be blank")]
    InvalidBookmarkDocKey,
    #[error("bookmark name must contain 1 to {BOOKMARK_NAME_MAX_CHARS} characters")]
    InvalidBookmarkName,
    #[error("invalid calendar date")]
    InvalidDate,
    #[error("zoom must be finite and positive")]
    InvalidZoom,
    #[error("could not enable WAL for the history database (journal mode: {0})")]
    JournalMode(String),
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct HistoryEntry {
    pub open_id: OpenId,
    pub doc_key: String,
    pub display_name: String,
    pub opened_ms: i64,
    pub utc_offset_minutes: i32,
    pub favorite: bool,
    pub last_known_path_hint: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Bookmark {
    pub id: i64,
    pub doc_key: String,
    /// One-based page number.
    pub page: u32,
    pub name: String,
    pub created_ms: i64,
    pub display_name: Option<String>,
}

#[derive(Debug, Clone, PartialEq)]
pub struct RecentDocument {
    pub doc_key: String,
    pub display_name: String,
    pub last_known_path_hint: Option<String>,
    pub page_count: Option<u32>,
    pub favorite: bool,
    pub last_page: u32,
    pub last_zoom: f64,
    pub last_opened_ms: i64,
}

/// UTC time bounds are inclusive at the start and exclusive at the end.
#[derive(Debug, Clone, Copy, Default)]
pub struct HistoryFilter {
    pub favorites_only: bool,
    pub from_ms: Option<i64>,
    pub to_ms: Option<i64>,
}

pub struct HistoryStore {
    conn: Connection,
}

impl HistoryStore {
    pub fn open(path: impl AsRef<Path>) -> Result<Self, HistoryError> {
        Self::initialize(Connection::open(path)?, true)
    }

    pub fn open_in_memory() -> Result<Self, HistoryError> {
        Self::initialize(Connection::open_in_memory()?, false)
    }

    fn initialize(mut conn: Connection, file_backed: bool) -> Result<Self, HistoryError> {
        conn.pragma_update(None, "foreign_keys", true)?;
        migrate(&mut conn)?;
        if file_backed {
            let mode: String = conn.query_row("PRAGMA journal_mode = WAL", [], |row| row.get(0))?;
            if mode != "wal" {
                return Err(HistoryError::JournalMode(mode));
            }
        }
        let flags = FunctionFlags::SQLITE_UTF8 | FunctionFlags::SQLITE_DETERMINISTIC;
        conn.create_scalar_function("history_local_day", 2, flags, |ctx| {
            let opened_ms: i64 = ctx.get(0)?;
            let offset_minutes: i32 = ctx.get(1)?;
            let offset_ms = i64::from(offset_minutes) * 60_000;
            Ok(opened_ms.div_euclid(DAY_MS)
                + (opened_ms.rem_euclid(DAY_MS) + offset_ms).div_euclid(DAY_MS))
        })?;
        conn.create_scalar_function("history_lower", 1, flags, |ctx| {
            Ok(ctx.get::<String>(0)?.to_lowercase())
        })?;
        Ok(Self { conn })
    }

    /// Rekey a batch without changing open IDs, positions, or favorites.
    /// A conflicting destination aborts the transaction.
    pub fn relocate_documents(
        &mut self,
        changes: &[(String, String, String, String)],
    ) -> Result<(), HistoryError> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        for (old_key, new_key, name, path) in changes {
            tx.execute(
                "UPDATE documents SET doc_key = ?2, display_name = ?3,
                    last_known_path_hint = ?4 WHERE doc_key = ?1",
                params![old_key, new_key, name, path],
            )?;
            tx.execute(
                "UPDATE bookmarks SET doc_key = ?2 WHERE doc_key = ?1",
                params![old_key, new_key],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    /// Records an open and snapshots the remembered zero-based page. Returns
    /// `None` when recording is disabled. The path hint is optional.
    pub fn record_open(
        &mut self,
        doc_key: &str,
        display_name: &str,
        path_hint: Option<&str>,
        now_ms: i64,
        utc_offset_min: i32,
    ) -> Result<Option<OpenId>, HistoryError> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        if !read_setting::<bool>(&tx, "recording_enabled")?.unwrap_or(true) {
            return Ok(None);
        }
        let (document_id, page): (i64, u32) = tx.query_row(
            "INSERT INTO documents (doc_key, display_name, last_known_path_hint, last_opened_ms)
             VALUES (?1, ?2, ?3, ?4)
             ON CONFLICT(doc_key) DO UPDATE SET
                display_name = excluded.display_name,
                last_known_path_hint = COALESCE(excluded.last_known_path_hint, last_known_path_hint),
                last_opened_ms = MAX(last_opened_ms, excluded.last_opened_ms)
             RETURNING id, last_page",
            params![doc_key, display_name, path_hint, now_ms],
            |row| Ok((row.get(0)?, row.get(1)?)),
        )?;
        let open_id = tx.query_row(
            "INSERT INTO opens (document_id, opened_ms, utc_offset_minutes, page_at_open)
             VALUES (?1, ?2, ?3, ?4) RETURNING id",
            params![document_id, now_ms, utc_offset_min, page],
            |row| row.get(0),
        )?;
        tx.commit()?;
        Ok(Some(open_id))
    }

    /// Repeated closes and closes of deleted opens have no effect.
    pub fn record_close(
        &mut self,
        open_id: OpenId,
        now_ms: i64,
        last_page: u32,
        last_zoom: f64,
    ) -> Result<(), HistoryError> {
        if !last_zoom.is_finite() || last_zoom <= 0.0 {
            return Err(HistoryError::InvalidZoom);
        }
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let open: Option<(i64, i64)> = tx
            .query_row(
                "SELECT document_id, opened_ms FROM opens WHERE id = ?1 AND duration_ms IS NULL",
                [open_id],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?;
        if let Some((document_id, opened_ms)) = open {
            let duration_ms = now_ms.saturating_sub(opened_ms).max(0);
            tx.execute(
                "UPDATE opens SET duration_ms = ?1 WHERE id = ?2",
                params![duration_ms, open_id],
            )?;
            tx.execute(
                "UPDATE documents SET last_page = ?1, last_zoom = ?2 WHERE id = ?3",
                params![last_page, last_zoom, document_id],
            )?;
        }
        tx.commit()?;
        Ok(())
    }

    /// Checkpoint a live open without changing its duration.
    pub fn save_position(
        &mut self,
        open_id: OpenId,
        last_page: u32,
        last_zoom: f64,
    ) -> Result<(), HistoryError> {
        if !last_zoom.is_finite() || last_zoom <= 0.0 {
            return Err(HistoryError::InvalidZoom);
        }
        self.conn.execute(
            "UPDATE documents SET last_page = ?1, last_zoom = ?2
             WHERE id = (SELECT document_id FROM opens WHERE id = ?3 AND duration_ms IS NULL)
               AND COALESCE((SELECT value FROM settings WHERE key = 'recording_enabled'), 1) != 0",
            params![last_page, last_zoom, open_id],
        )?;
        Ok(())
    }

    pub fn reading_position(&self, doc_key: &str) -> Result<Option<(u32, f64)>, HistoryError> {
        Ok(self
            .conn
            .query_row(
                "SELECT last_page, last_zoom FROM documents WHERE doc_key = ?1",
                [doc_key],
                |row| Ok((row.get(0)?, row.get(1)?)),
            )
            .optional()?)
    }

    /// Returns newest first, strictly before the optional UTC timestamp.
    /// Use `timeline_after` to continue a page that may end on a shared timestamp.
    pub fn timeline(
        &self,
        before_ms: Option<i64>,
        limit: u32,
    ) -> Result<Vec<HistoryEntry>, HistoryError> {
        match before_ms {
            Some(ms) => self.entries("WHERE o.opened_ms < ?1", "LIMIT ?2", params![ms, limit]),
            None => self.entries("", "LIMIT ?1", [limit]),
        }
    }

    /// Continues after the last returned entry in descending (time, ID) order.
    pub fn timeline_after(
        &self,
        entry: &HistoryEntry,
        limit: u32,
    ) -> Result<Vec<HistoryEntry>, HistoryError> {
        self.timeline_after_key(entry.opened_ms, entry.open_id, limit)
    }

    pub fn timeline_after_key(
        &self,
        opened_ms: i64,
        open_id: OpenId,
        limit: u32,
    ) -> Result<Vec<HistoryEntry>, HistoryError> {
        self.entries(
            "WHERE (o.opened_ms, o.id) < (?1, ?2)",
            "LIMIT ?3",
            params![opened_ms, open_id, limit],
        )
    }

    pub fn calendar_month(&self, year: i32, month: u32) -> Result<Vec<(u32, u64)>, HistoryError> {
        let start = civil_day(year, month, 1)?;
        let end = start + i64::from(days_in_month(year, month));
        let mut stmt = self.conn.prepare(
            "SELECT local_day - ?1 + 1, COUNT(*) FROM
                (SELECT history_local_day(opened_ms, utc_offset_minutes) AS local_day FROM opens)
             WHERE local_day >= ?1 AND local_day < ?2 GROUP BY local_day ORDER BY local_day",
        )?;
        // rusqlite 0.41 は既定で u64 の FromSql を持たないため i64 で読んで変換する（COUNT は非負）。
        let rows = stmt.query_map(params![start, end], |row| {
            let count: i64 = row.get(1)?;
            Ok((row.get(0)?, count.unsigned_abs()))
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn entries_on_day(
        &self,
        year: i32,
        month: u32,
        day: u32,
    ) -> Result<Vec<HistoryEntry>, HistoryError> {
        let day = civil_day(year, month, day)?;
        self.entries(
            "WHERE history_local_day(o.opened_ms, o.utc_offset_minutes) = ?1",
            "",
            [day],
        )
    }

    pub fn search(
        &self,
        query: &str,
        filter: HistoryFilter,
        limit: u32,
    ) -> Result<Vec<HistoryEntry>, HistoryError> {
        let mut pattern = String::from("%");
        for ch in query.to_lowercase().chars() {
            if matches!(ch, '%' | '_' | '\\') {
                pattern.push('\\');
            }
            pattern.push(ch);
        }
        pattern.push('%');
        self.entries(
            "WHERE history_lower(d.display_name) LIKE ?1 ESCAPE '\\'
             AND (NOT ?2 OR d.favorite)
             AND (?3 IS NULL OR o.opened_ms >= ?3)
             AND (?4 IS NULL OR o.opened_ms < ?4)",
            "LIMIT ?5",
            params![
                pattern,
                filter.favorites_only,
                filter.from_ms,
                filter.to_ms,
                limit
            ],
        )
    }

    fn entries(
        &self,
        predicate: &str,
        limit: &str,
        params: impl Params,
    ) -> Result<Vec<HistoryEntry>, HistoryError> {
        let mut stmt = self
            .conn
            .prepare_cached(&format!("{ENTRY_SELECT} {predicate} {ENTRY_ORDER} {limit}"))?;
        let rows = stmt.query_map(params, |row| {
            Ok(HistoryEntry {
                open_id: row.get(0)?,
                doc_key: row.get(1)?,
                display_name: row.get(2)?,
                opened_ms: row.get(3)?,
                utc_offset_minutes: row.get(4)?,
                favorite: row.get(5)?,
                last_known_path_hint: row.get(6)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn recent_documents(&self, limit: u32) -> Result<Vec<RecentDocument>, HistoryError> {
        let mut stmt = self.conn.prepare(
            "SELECT doc_key, display_name, last_known_path_hint, page_count, favorite,
                    last_page, last_zoom, last_opened_ms
             FROM documents ORDER BY last_opened_ms DESC, id DESC LIMIT ?1",
        )?;
        let rows = stmt.query_map([limit], |row| {
            Ok(RecentDocument {
                doc_key: row.get(0)?,
                display_name: row.get(1)?,
                last_known_path_hint: row.get(2)?,
                page_count: row.get(3)?,
                favorite: row.get(4)?,
                last_page: row.get(5)?,
                last_zoom: row.get(6)?,
                last_opened_ms: row.get(7)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn set_favorite(&self, doc_key: &str, favorite: bool) -> Result<(), HistoryError> {
        self.conn.execute(
            "UPDATE documents SET favorite = ?1 WHERE doc_key = ?2",
            params![favorite, doc_key],
        )?;
        Ok(())
    }

    pub fn delete_open(&self, open_id: OpenId) -> Result<(), HistoryError> {
        self.conn
            .execute("DELETE FROM opens WHERE id = ?1", [open_id])?;
        Ok(())
    }

    pub fn add_bookmark(
        &self,
        doc_key: &str,
        page: u32,
        name: &str,
        created_ms: i64,
    ) -> Result<i64, HistoryError> {
        if page == 0 {
            return Err(HistoryError::InvalidBookmarkPage);
        }
        if doc_key.trim().is_empty() {
            return Err(HistoryError::InvalidBookmarkDocKey);
        }
        let name = bookmark_name(name)?;
        Ok(self.conn.query_row(
            "INSERT INTO bookmarks (doc_key, page, name, created_ms)
             VALUES (?1, ?2, ?3, ?4) RETURNING id",
            params![doc_key, page, name, created_ms],
            |row| row.get(0),
        )?)
    }

    pub fn rename_bookmark(&self, id: i64, name: &str) -> Result<(), HistoryError> {
        self.conn.execute(
            "UPDATE bookmarks SET name = ?1 WHERE id = ?2",
            params![bookmark_name(name)?, id],
        )?;
        Ok(())
    }

    pub fn delete_bookmark(&self, id: i64) -> Result<(), HistoryError> {
        self.conn
            .execute("DELETE FROM bookmarks WHERE id = ?1", [id])?;
        Ok(())
    }

    pub fn list_bookmarks(&self, doc_key: Option<&str>) -> Result<Vec<Bookmark>, HistoryError> {
        let filter = match doc_key {
            Some(_) => "WHERE b.doc_key = ?1",
            None => "",
        };
        let mut stmt = self
            .conn
            .prepare(&format!("{BOOKMARK_SELECT} {filter} {BOOKMARK_ORDER}"))?;
        let rows = stmt.query_map(rusqlite::params_from_iter(doc_key), |row| {
            Ok(Bookmark {
                id: row.get(0)?,
                doc_key: row.get(1)?,
                page: row.get(2)?,
                name: row.get(3)?,
                created_ms: row.get(4)?,
                display_name: row.get(5)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    pub fn delete_document_history(&mut self, doc_key: &str) -> Result<(), HistoryError> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute("DELETE FROM documents WHERE doc_key = ?1", [doc_key])?;
        tx.execute("DELETE FROM bookmarks WHERE doc_key = ?1", [doc_key])?;
        tx.commit()?;
        Ok(())
    }

    /// Deletes opens in the half-open UTC interval `[from_ms, to_ms)`.
    pub fn delete_range(&self, from_ms: i64, to_ms: i64) -> Result<(), HistoryError> {
        self.conn.execute(
            "DELETE FROM opens WHERE opened_ms >= ?1 AND opened_ms < ?2",
            params![from_ms, to_ms],
        )?;
        Ok(())
    }

    /// Clears history, bookmarks and remembered document state, preserving settings.
    pub fn clear_all(&mut self) -> Result<(), HistoryError> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        tx.execute("DELETE FROM documents", [])?;
        tx.execute("DELETE FROM bookmarks", [])?;
        tx.commit()?;
        Ok(())
    }

    pub fn set_recording_enabled(&self, enabled: bool) -> Result<(), HistoryError> {
        self.set_setting("recording_enabled", i64::from(enabled))
    }

    pub fn recording_enabled(&self) -> Result<bool, HistoryError> {
        Ok(read_setting(&self.conn, "recording_enabled")?.unwrap_or(true))
    }

    pub fn set_retention_days(&self, days: Option<u32>) -> Result<(), HistoryError> {
        match days {
            Some(days) => self.set_setting("retention_days", i64::from(days)),
            None => {
                self.conn
                    .execute("DELETE FROM settings WHERE key = 'retention_days'", [])?;
                Ok(())
            }
        }
    }

    pub fn retention_days(&self) -> Result<Option<u32>, HistoryError> {
        Ok(read_setting(&self.conn, "retention_days")?)
    }

    pub fn apply_retention(&mut self, now_ms: i64) -> Result<usize, HistoryError> {
        let tx = self
            .conn
            .transaction_with_behavior(TransactionBehavior::Immediate)?;
        let deleted = if let Some(days) = read_setting::<u32>(&tx, "retention_days")? {
            let cutoff = now_ms.saturating_sub(i64::from(days) * DAY_MS);
            tx.execute("DELETE FROM opens WHERE opened_ms < ?1", [cutoff])?
        } else {
            0
        };
        tx.commit()?;
        Ok(deleted)
    }

    fn set_setting(&self, key: &str, value: i64) -> Result<(), HistoryError> {
        self.conn.execute(
            "INSERT INTO settings (key, value) VALUES (?1, ?2)
             ON CONFLICT(key) DO UPDATE SET value = excluded.value",
            params![key, value],
        )?;
        Ok(())
    }
}

fn bookmark_name(name: &str) -> Result<&str, HistoryError> {
    let name = name.trim();
    if name.is_empty()
        || name.chars().take(BOOKMARK_NAME_MAX_CHARS + 1).count() > BOOKMARK_NAME_MAX_CHARS
    {
        return Err(HistoryError::InvalidBookmarkName);
    }
    Ok(name)
}

fn read_setting<T: rusqlite::types::FromSql>(
    conn: &Connection,
    key: &str,
) -> rusqlite::Result<Option<T>> {
    conn.query_row("SELECT value FROM settings WHERE key = ?1", [key], |row| {
        row.get(0)
    })
    .optional()
}

const SCHEMA_V1: &str = "CREATE TABLE documents (
    id INTEGER PRIMARY KEY,
    doc_key TEXT NOT NULL UNIQUE,
    display_name TEXT NOT NULL,
    last_known_path_hint TEXT,
    page_count INTEGER,
    favorite INTEGER NOT NULL DEFAULT 0,
    last_page INTEGER NOT NULL DEFAULT 0,
    last_zoom REAL NOT NULL DEFAULT 1.0,
    last_opened_ms INTEGER NOT NULL
);
CREATE TABLE opens (
    id INTEGER PRIMARY KEY AUTOINCREMENT,
    document_id INTEGER NOT NULL REFERENCES documents(id) ON DELETE CASCADE,
    opened_ms INTEGER NOT NULL,
    utc_offset_minutes INTEGER NOT NULL,
    page_at_open INTEGER NOT NULL,
    duration_ms INTEGER
);
CREATE TABLE settings (key TEXT PRIMARY KEY NOT NULL, value INTEGER NOT NULL);
CREATE INDEX opens_time ON opens(opened_ms DESC, id DESC);
CREATE INDEX opens_document_time ON opens(document_id, opened_ms DESC);
CREATE INDEX documents_recent ON documents(last_opened_ms DESC, id DESC);
CREATE TRIGGER update_document_after_open_delete AFTER DELETE ON opens
WHEN EXISTS (SELECT 1 FROM documents WHERE id = OLD.document_id)
BEGIN
    DELETE FROM documents WHERE id = OLD.document_id
        AND NOT EXISTS (SELECT 1 FROM opens WHERE document_id = OLD.document_id);
    UPDATE documents SET last_opened_ms =
        (SELECT MAX(opened_ms) FROM opens WHERE document_id = OLD.document_id)
    WHERE id = OLD.document_id AND last_opened_ms = OLD.opened_ms;
END;";

fn migrate(conn: &mut Connection) -> Result<(), HistoryError> {
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let mut version: i64 = tx.pragma_query_value(None, "user_version", |row| row.get(0))?;
    if !(0..=SCHEMA_VERSION).contains(&version) {
        return Err(HistoryError::UnsupportedSchema(version));
    }
    while version < SCHEMA_VERSION {
        match version {
            0 => tx.execute_batch(SCHEMA_V1)?,
            // A bookmark is explicit user data. The history trigger may remove
            // the document row when its last open expires.
            1 => tx.execute_batch(
                "CREATE TABLE bookmarks (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    doc_key TEXT NOT NULL CHECK (length(trim(doc_key)) > 0),
                    page INTEGER NOT NULL CHECK (page BETWEEN 1 AND 4294967295),
                    name TEXT NOT NULL,
                    created_ms INTEGER NOT NULL
                );
                CREATE INDEX bookmarks_time ON bookmarks(created_ms DESC, id DESC);
                CREATE INDEX bookmarks_document_time ON bookmarks(doc_key, created_ms DESC, id DESC);",
            )?,
            _ => return Err(HistoryError::UnsupportedSchema(version)),
        }
        version += 1;
        tx.pragma_update(None, "user_version", version)?;
    }
    tx.commit()?;
    Ok(())
}

fn days_in_month(year: i32, month: u32) -> u32 {
    match month {
        2 if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) => 29,
        2 => 28,
        4 | 6 | 9 | 11 => 30,
        1 | 3 | 5 | 7 | 8 | 10 | 12 => 31,
        _ => 0,
    }
}

/// Proleptic Gregorian date to days relative to 1970-01-01.
fn civil_day(year: i32, month: u32, day: u32) -> Result<i64, HistoryError> {
    if day == 0 || day > days_in_month(year, month) {
        return Err(HistoryError::InvalidDate);
    }
    // Count Gregorian leap days before the year, including for years <= 0.
    let prior_year = i64::from(year) - 1;
    let days_before_year = 365 * prior_year + prior_year.div_euclid(4) - prior_year.div_euclid(100)
        + prior_year.div_euclid(400);
    let days_before_month: u32 = (1..month).map(|m| days_in_month(year, m)).sum();
    Ok(days_before_year + i64::from(days_before_month + day - 1) - 719_162)
}

#[cfg(test)]
#[allow(clippy::unwrap_used)]
mod tests {
    #[test]
    fn relocating_history_keeps_open_ids_and_rolls_back_conflicting_batches() {
        let mut store = HistoryStore::open_in_memory().unwrap();
        let open = store
            .record_open("old", "old.pdf", None, 100, 0)
            .unwrap()
            .unwrap();
        store
            .record_open("occupied", "other.pdf", None, 200, 0)
            .unwrap();
        store.set_favorite("old", true).unwrap();
        let bookmark = store.add_bookmark("old", 3, "chapter", 100).unwrap();
        let moved = (
            "old".into(),
            "new".into(),
            "new.pdf".into(),
            "/new.pdf".into(),
        );
        let conflict = (
            "new".into(),
            "occupied".into(),
            "other.pdf".into(),
            "/other.pdf".into(),
        );
        assert!(store
            .relocate_documents(&[moved.clone(), conflict])
            .is_err());
        assert_eq!(store.timeline(None, 10).unwrap()[1].doc_key, "old");
        assert_eq!(store.list_bookmarks(Some("old")).unwrap()[0].id, bookmark);

        store.relocate_documents(&[moved]).unwrap();
        store.save_position(open, 4, 1.5).unwrap();
        assert_eq!(store.reading_position("new").unwrap(), Some((4, 1.5)));
        assert_eq!(store.reading_position("old").unwrap(), None);
        let entries = store.timeline(None, 10).unwrap();
        let entry = &entries[1];
        assert_eq!(entry.open_id, open);
        assert_eq!(entry.doc_key, "new");
        assert_eq!(entry.display_name, "new.pdf");
        assert_eq!(entry.last_known_path_hint.as_deref(), Some("/new.pdf"));
        assert!(entry.favorite);
        assert_eq!(store.list_bookmarks(Some("new")).unwrap()[0].id, bookmark);
    }
    use super::*;
    use std::time::{Duration, Instant};

    fn record(store: &mut HistoryStore, key: &str, name: &str, ms: i64, offset: i32) -> OpenId {
        store
            .record_open(key, name, None, ms, offset)
            .unwrap()
            .unwrap()
    }

    #[test]
    fn records_and_remembers_position() {
        let mut store = HistoryStore::open_in_memory().unwrap();
        assert_eq!(store.reading_position("a").unwrap(), None);
        let first = store
            .record_open("a", "First", Some("hint"), 10, 0)
            .unwrap()
            .unwrap();
        assert_eq!(store.reading_position("a").unwrap(), Some((0, 1.0)));
        store.save_position(first, 4, 1.5).unwrap();
        assert_eq!(store.reading_position("a").unwrap(), Some((4, 1.5)));
        store.set_recording_enabled(false).unwrap();
        store.save_position(first, 5, 1.6).unwrap();
        assert_eq!(store.reading_position("a").unwrap(), Some((4, 1.5)));
        store.set_recording_enabled(true).unwrap();
        assert!(matches!(
            store.record_close(first, 20, 7, f64::NAN),
            Err(HistoryError::InvalidZoom)
        ));
        store.record_close(first, 25, 7, 2.0).unwrap();
        store.record_close(first, 26, 9, 3.0).unwrap();
        store.save_position(first, 11, 4.0).unwrap();
        assert_eq!(store.reading_position("a").unwrap(), Some((7, 2.0)));
        store.set_favorite("a", true).unwrap();
        let second = record(&mut store, "a", "Renamed", 30, 540);
        let first_duration: i64 = store
            .conn
            .query_row(
                "SELECT duration_ms FROM opens WHERE id = ?1",
                [first],
                |row| row.get(0),
            )
            .unwrap();
        let page: u32 = store
            .conn
            .query_row(
                "SELECT page_at_open FROM opens WHERE id = ?1",
                [second],
                |row| row.get(0),
            )
            .unwrap();
        assert_eq!((first_duration, page), (15, 7));
        record(&mut store, "b", "Other", 20, 0);
        let recent = store.recent_documents(10).unwrap();
        assert_eq!(recent.len(), 2);
        assert_eq!(
            recent[0],
            RecentDocument {
                doc_key: "a".into(),
                display_name: "Renamed".into(),
                last_known_path_hint: Some("hint".into()),
                page_count: None,
                favorite: true,
                last_page: 7,
                last_zoom: 2.0,
                last_opened_ms: 30,
            }
        );
        assert_eq!(store.recent_documents(1).unwrap(), recent[..1]);
        assert_eq!(
            store.timeline(None, 1).unwrap()[0]
                .last_known_path_hint
                .as_deref(),
            Some("hint")
        );
    }

    #[test]
    fn paginates_with_and_without_timestamp_ties() {
        let mut store = HistoryStore::open_in_memory().unwrap();
        let oldest = record(&mut store, "a", "A", i64::MIN, 0);
        let older = record(&mut store, "a", "A", 10, 0);
        let tied = record(&mut store, "a", "A", 10, 0);
        let newest = record(&mut store, "a", "A", i64::MAX, 0);
        let first = store.timeline(None, 2).unwrap();
        assert_eq!([first[0].open_id, first[1].open_id], [newest, tied]);
        let second = store.timeline_after(&first[1], 2).unwrap();
        assert_eq!([second[0].open_id, second[1].open_id], [older, oldest]);
        assert_eq!(store.timeline_after_key(10, tied, 2).unwrap(), second);
        assert!(store.timeline_after(&second[1], 2).unwrap().is_empty());
        assert_eq!(store.timeline(Some(10), 50).unwrap()[0].open_id, oldest);
        assert!(store.timeline(None, 0).unwrap().is_empty());
    }

    #[test]
    fn calendar_uses_each_opens_local_offset() {
        let mut store = HistoryStore::open_in_memory().unwrap();
        // 1970-01-01 00:00 UTC is still December in UTC-05:00.
        let december = record(&mut store, "a", "A", 0, -300);
        let january = record(&mut store, "a", "A", -1, 540);
        assert_eq!(store.calendar_month(1969, 12).unwrap(), [(31, 1)]);
        assert_eq!(store.calendar_month(1970, 1).unwrap(), [(1, 1)]);
        assert_eq!(
            store.entries_on_day(1969, 12, 31).unwrap()[0].open_id,
            december
        );
        assert_eq!(
            store.entries_on_day(1970, 1, 1).unwrap()[0].open_id,
            january
        );

        // 2024-03-01 04:30 UTC falls on different days at winter and summer offsets.
        let march = 1_709_267_400_000;
        let winter = record(&mut store, "a", "A", march, -300);
        let summer = record(&mut store, "a", "A", march, -240);
        assert_eq!(store.calendar_month(2024, 2).unwrap(), [(29, 1)]);
        assert_eq!(store.calendar_month(2024, 3).unwrap(), [(1, 1)]);
        assert_eq!(
            store.entries_on_day(2024, 2, 29).unwrap()[0].open_id,
            winter
        );
        assert_eq!(store.entries_on_day(2024, 3, 1).unwrap()[0].open_id, summer);
        assert!(matches!(
            store.entries_on_day(1900, 2, 29),
            Err(HistoryError::InvalidDate)
        ));
        assert!(matches!(
            store.calendar_month(2024, 13),
            Err(HistoryError::InvalidDate)
        ));
        assert!(store.calendar_month(2000, 2).unwrap().is_empty());
    }

    #[test]
    fn searches_literal_substrings_and_filters() {
        let mut store = HistoryStore::open_in_memory().unwrap();
        let literal = record(&mut store, "a", "資料 A%_Ä\\.pdf", 10, 0);
        record(&mut store, "b", "資料 AXXä.pdf", 20, 0);
        for query in ["%", "_", "\\", "a%_ä"] {
            let hits = store.search(query, HistoryFilter::default(), 10).unwrap();
            assert_eq!(hits.len(), 1);
            assert_eq!(hits[0].open_id, literal);
        }
        assert_eq!(
            store
                .search("資料", HistoryFilter::default(), 10)
                .unwrap()
                .len(),
            2
        );
        store.set_favorite("a", true).unwrap();
        store.set_favorite("b", true).unwrap();
        let filter = HistoryFilter {
            favorites_only: true,
            from_ms: Some(10),
            to_ms: Some(20),
        };
        assert_eq!(store.search("資料", filter, 1).unwrap()[0].open_id, literal);
        store.set_favorite("a", false).unwrap();
        assert!(store.search("資料", filter, 10).unwrap().is_empty());
    }

    #[test]
    fn deletes_opens_documents_and_ranges() {
        let mut store = HistoryStore::open_in_memory().unwrap();
        for time in [10, 20, 30] {
            record(&mut store, "a", "A", time, 0);
        }
        let latest = record(&mut store, "a", "A", 40, 0);
        record(&mut store, "b", "B", 35, 0);
        store.delete_open(latest).unwrap();
        store.record_close(latest, 50, 2, 2.0).unwrap();
        assert_eq!(store.reading_position("a").unwrap(), Some((0, 1.0)));
        assert_eq!(store.recent_documents(2).unwrap()[0].doc_key, "b");
        store.delete_range(20, 30).unwrap();
        assert_eq!(
            store
                .timeline(None, 10)
                .unwrap()
                .iter()
                .map(|e| e.opened_ms)
                .collect::<Vec<_>>(),
            [35, 30, 10]
        );
        store.delete_document_history("a").unwrap();
        let opens: u32 = store
            .conn
            .query_row("SELECT COUNT(*) FROM opens", [], |row| row.get(0))
            .unwrap();
        assert_eq!(opens, 1);
        assert_eq!(store.reading_position("a").unwrap(), None);
        store.set_recording_enabled(false).unwrap();
        store.clear_all().unwrap();
        assert!(store.timeline(None, 10).unwrap().is_empty());
        assert!(store.recent_documents(10).unwrap().is_empty());
        assert!(!store.recording_enabled().unwrap());
        assert!(record_after_clear(&mut store, latest) > latest);
    }

    fn record_after_clear(store: &mut HistoryStore, deleted: OpenId) -> OpenId {
        store.set_recording_enabled(true).unwrap();
        let new_id = record(store, "b", "B", 60, 0);
        store.record_close(deleted, 70, 2, 2.0).unwrap();
        assert_eq!(store.reading_position("b").unwrap(), Some((0, 1.0)));
        new_id
    }

    #[test]
    fn recording_and_retention_settings() {
        let mut store = HistoryStore::open_in_memory().unwrap();
        assert!(store.recording_enabled().unwrap());
        record(&mut store, "old", "Old", -1, 0);
        record(&mut store, "keep", "Keep", 0, 0);
        store.set_recording_enabled(false).unwrap();
        assert_eq!(
            store
                .record_open("keep", "Changed", Some("new"), 1, 0)
                .unwrap(),
            None
        );
        assert_eq!(store.record_open("new", "New", None, 1, 0).unwrap(), None);
        assert_eq!(store.recent_documents(1).unwrap()[0].display_name, "Keep");
        assert_eq!(store.reading_position("new").unwrap(), None);
        assert_eq!(store.apply_retention(DAY_MS).unwrap(), 0);
        store.set_retention_days(Some(1)).unwrap();
        assert_eq!(store.apply_retention(DAY_MS).unwrap(), 1);
        assert_eq!(store.reading_position("old").unwrap(), None);
        assert_eq!(store.timeline(None, 10).unwrap()[0].opened_ms, 0);
        store.set_retention_days(None).unwrap();
        assert_eq!(store.apply_retention(i64::MAX).unwrap(), 0);
    }

    #[test]
    fn migrates_empty_file_and_persists_across_reopen() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("history.sqlite");
        std::fs::File::create(&path).unwrap();
        let open_id;
        {
            let mut store = HistoryStore::open(&path).unwrap();
            let version: i64 = store
                .conn
                .pragma_query_value(None, "user_version", |row| row.get(0))
                .unwrap();
            let mode: String = store
                .conn
                .pragma_query_value(None, "journal_mode", |row| row.get(0))
                .unwrap();
            assert_eq!(version, SCHEMA_VERSION);
            assert_eq!(mode, "wal");
            open_id = store
                .record_open("uri", "レポート", Some("path"), 42, 540)
                .unwrap()
                .unwrap();
            store.record_close(open_id, 60, 3, 1.5).unwrap();
            store.set_favorite("uri", true).unwrap();
            store.set_retention_days(Some(2)).unwrap();
            store.set_recording_enabled(false).unwrap();
        }
        let mut store = HistoryStore::open(&path).unwrap();
        let entry = &store.timeline(None, 10).unwrap()[0];
        assert_eq!(entry.open_id, open_id);
        assert_eq!(entry.doc_key, "uri");
        assert_eq!(entry.display_name, "レポート");
        assert_eq!(entry.last_known_path_hint.as_deref(), Some("path"));
        assert_eq!(entry.utc_offset_minutes, 540);
        assert!(entry.favorite);
        assert_eq!(store.reading_position("uri").unwrap(), Some((3, 1.5)));
        assert!(!store.recording_enabled().unwrap());
        assert_eq!(store.apply_retention(3 * DAY_MS).unwrap(), 1);
        store
            .conn
            .pragma_update(None, "user_version", SCHEMA_VERSION + 1)
            .unwrap();
        drop(store);
        assert!(matches!(
            HistoryStore::open(&path),
            Err(HistoryError::UnsupportedSchema(version)) if version == SCHEMA_VERSION + 1
        ));
    }

    #[test]
    fn migrates_v1_history_without_losing_data() -> Result<(), Box<dyn std::error::Error>> {
        let dir = tempfile::tempdir()?;
        let path = dir.path().join("v1.sqlite");
        {
            let conn = Connection::open(&path)?;
            conn.execute_batch(SCHEMA_V1)?;
            conn.pragma_update(None, "user_version", 1)?;
            conn.execute_batch(
                "INSERT INTO documents (id, doc_key, display_name, last_opened_ms, last_page)
                 VALUES (1, 'doc', 'Original', 42, 3);
                 INSERT INTO opens (document_id, opened_ms, utc_offset_minutes, page_at_open)
                 VALUES (1, 42, 540, 0);
                 INSERT INTO settings VALUES ('recording_enabled', 0);",
            )?;
        }
        let store = HistoryStore::open(&path)?;
        assert_eq!(store.reading_position("doc")?, Some((3, 1.0)));
        assert_eq!(store.timeline(None, 10)?[0].display_name, "Original");
        assert!(!store.recording_enabled()?);
        assert!(store.list_bookmarks(None)?.is_empty());
        let id = store.add_bookmark("doc", 4, "Save", 100)?;
        drop(store);

        let reopened = HistoryStore::open(&path)?;
        let row = &reopened.list_bookmarks(None)?[0];
        assert_eq!(row.id, id);
        assert_eq!(row.display_name.as_deref(), Some("Original"));
        Ok(())
    }

    #[test]
    fn failed_v2_migration_rolls_back_and_can_retry() -> Result<(), HistoryError> {
        let mut conn = Connection::open_in_memory()?;
        conn.execute_batch(SCHEMA_V1)?;
        conn.pragma_update(None, "user_version", 1)?;
        conn.execute_batch(
            "INSERT INTO settings VALUES ('recording_enabled', 0);
             CREATE INDEX bookmarks_document_time ON opens(opened_ms);",
        )?;

        assert!(matches!(migrate(&mut conn), Err(HistoryError::Database(_))));
        let version: i64 = conn.pragma_query_value(None, "user_version", |row| row.get(0))?;
        assert_eq!(version, 1);
        let new_objects: i64 = conn.query_row(
            "SELECT count(*) FROM sqlite_schema WHERE name IN ('bookmarks', 'bookmarks_time')",
            [],
            |row| row.get(0),
        )?;
        assert_eq!(new_objects, 0);

        conn.execute_batch("DROP INDEX bookmarks_document_time;")?;
        migrate(&mut conn)?;
        let version: i64 = conn.pragma_query_value(None, "user_version", |row| row.get(0))?;
        assert_eq!(version, 2);
        let setting: i64 = conn.query_row(
            "SELECT value FROM settings WHERE key = 'recording_enabled'",
            [],
            |row| row.get(0),
        )?;
        assert_eq!(setting, 0);
        Ok(())
    }

    #[test]
    fn bookmarks_crud_and_order() -> Result<(), HistoryError> {
        let store = HistoryStore::open_in_memory()?;
        let first = store.add_bookmark("a", 12, "first", 10)?;
        let newer = store.add_bookmark("b", 2, "newer", 20)?;
        let tied = store.add_bookmark("a", 12, "tied", 20)?;
        let ids = |key| -> Result<Vec<_>, HistoryError> {
            Ok(store
                .list_bookmarks(key)?
                .into_iter()
                .map(|row| row.id)
                .collect())
        };
        assert_eq!(ids(None)?, [tied, newer, first]);
        assert_eq!(ids(Some("a"))?, [tied, first]);
        store.rename_bookmark(tied, "  新しい名前  ")?;
        assert_eq!(
            store.list_bookmarks(Some("a"))?[0],
            Bookmark {
                id: tied,
                doc_key: "a".into(),
                page: 12,
                name: "新しい名前".into(),
                created_ms: 20,
                display_name: None,
            }
        );
        store.delete_bookmark(tied)?;
        store.delete_bookmark(tied)?;
        assert_eq!(ids(None)?, [newer, first]);
        Ok(())
    }

    #[test]
    fn bookmarks_follow_explicit_document_deletion() -> Result<(), HistoryError> {
        let mut store = HistoryStore::open_in_memory()?;
        store.record_open("a", "A", None, 10, 0)?;
        store.record_open("b", "B", None, DAY_MS, 0)?;
        store.add_bookmark("a", 12, "a", 10)?;
        store.add_bookmark("b", 2, "b", 20)?;
        store.set_retention_days(Some(1))?;
        assert_eq!(store.apply_retention(2 * DAY_MS)?, 1);
        assert_eq!(store.list_bookmarks(None)?.len(), 2);
        store.delete_document_history("a")?;
        assert!(store.list_bookmarks(Some("a"))?.is_empty());
        assert_eq!(store.list_bookmarks(None)?.len(), 1);
        store.delete_document_history("b")?;
        assert!(store.list_bookmarks(None)?.is_empty());
        assert!(store.timeline(None, 10)?.is_empty());

        store.add_bookmark("c", 8, "c", 30)?;
        store.clear_all()?;
        assert!(store.list_bookmarks(None)?.is_empty());
        assert_eq!(store.retention_days()?, Some(1));
        Ok(())
    }

    #[test]
    fn deleting_open_records_preserves_bookmarks() -> Result<(), HistoryError> {
        let mut store = HistoryStore::open_in_memory()?;
        let first = store.record_open("a", "A", None, 10, 0)?;
        assert!(first.is_some());
        store.record_open("b", "B", None, 20, 0)?;
        let a = store.add_bookmark("a", 1, "A", 10)?;
        let b = store.add_bookmark("b", 2, "B", 20)?;

        if let Some(open_id) = first {
            store.delete_open(open_id)?;
        }
        assert_eq!(store.reading_position("a")?, None);
        assert_eq!(store.list_bookmarks(Some("a"))?[0].id, a);

        store.delete_range(20, 21)?;
        assert_eq!(store.reading_position("b")?, None);
        assert_eq!(store.list_bookmarks(Some("b"))?[0].id, b);
        Ok(())
    }

    #[test]
    fn bookmark_can_be_added_without_recording_or_document_row() -> Result<(), HistoryError> {
        let mut store = HistoryStore::open_in_memory()?;
        store.set_recording_enabled(false)?;
        assert_eq!(store.record_open("a", "A", None, 10, 0)?, None);
        assert_eq!(store.reading_position("a")?, None);
        let id = store.add_bookmark("a", 1, "A", 10)?;
        assert_eq!(store.reading_position("a")?, None);
        let rows = store.list_bookmarks(Some("a"))?;
        assert_eq!(rows[0].id, id);
        assert_eq!(rows[0].display_name, None);
        Ok(())
    }

    #[test]
    fn rejects_invalid_bookmark_inputs() -> Result<(), HistoryError> {
        let store = HistoryStore::open_in_memory()?;
        for doc_key in ["", "  ", "\t\n　"] {
            assert!(matches!(
                store.add_bookmark(doc_key, 1, "name", 10),
                Err(HistoryError::InvalidBookmarkDocKey)
            ));
        }
        assert!(matches!(
            store.add_bookmark("a", 0, "name", 10),
            Err(HistoryError::InvalidBookmarkPage)
        ));
        let max_name = "界".repeat(BOOKMARK_NAME_MAX_CHARS);
        let too_long = format!("{max_name}界");
        let id = store.add_bookmark("a", u32::MAX, &max_name, 10)?;
        for name in ["", "　 ", too_long.as_str()] {
            assert!(matches!(
                store.add_bookmark("a", 1, name, 10),
                Err(HistoryError::InvalidBookmarkName)
            ));
            assert!(matches!(
                store.rename_bookmark(id, name),
                Err(HistoryError::InvalidBookmarkName)
            ));
        }
        let rows = store.list_bookmarks(None)?;
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].name, max_name);
        Ok(())
    }

    const LARGE_HISTORY_START_MS: i64 = 1_704_067_200_000; // 2024-01-01 UTC

    fn large_history_opened_ms(i: i64) -> i64 {
        LARGE_HISTORY_START_MS + i * 365 * DAY_MS / 10_000
    }

    fn history_with_10_000_opens(path: &Path) -> HistoryStore {
        let mut store = HistoryStore::open(path).unwrap();
        for i in 0..10_000 {
            let key = format!("doc-{}", i % 1000);
            record(&mut store, &key, &key, large_history_opened_ms(i), 540);
        }
        store
    }

    #[test]
    fn history_queries_return_expected_results_for_10_000_opens() {
        let dir = tempfile::tempdir().unwrap();
        let store = history_with_10_000_opens(&dir.path().join("history.sqlite"));
        let timeline = store.timeline(None, 50).unwrap();
        let expected_timestamps: Vec<_> =
            (9_950..10_000).rev().map(large_history_opened_ms).collect();
        assert_eq!(
            timeline
                .iter()
                .map(|entry| entry.opened_ms)
                .collect::<Vec<_>>(),
            expected_timestamps
        );

        let calendar = store.calendar_month(2024, 6).unwrap();
        let mut expected_calendar: Vec<_> = (1..=30).map(|day| (day, 0)).collect();
        for i in 0..10_000 {
            // June begins 152 days after January 1 in leap year 2024 (UTC+09:00).
            let local_day = (large_history_opened_ms(i) - LARGE_HISTORY_START_MS
                + 9 * 60 * 60 * 1_000)
                / DAY_MS;
            if (152..182).contains(&local_day) {
                expected_calendar[(local_day - 152) as usize].1 += 1;
            }
        }
        assert_eq!(calendar, expected_calendar);
    }

    #[test]
    #[ignore = "perf: run with --ignored in the perf job"]
    fn history_queries_10_000_opens() {
        let dir = tempfile::tempdir().unwrap();
        let store = history_with_10_000_opens(&dir.path().join("performance.sqlite"));
        let mut timelines = [Duration::ZERO; 5];
        let mut calendars = [Duration::ZERO; 5];
        for i in 0..5 {
            let started = Instant::now();
            let _timeline = store.timeline(None, 50).unwrap();
            timelines[i] = started.elapsed();
            let started = Instant::now();
            let _calendar = store.calendar_month(2024, 6).unwrap();
            calendars[i] = started.elapsed();
        }
        let limit = Duration::from_millis(100);
        let mut medians = Vec::new();
        for (query, mut samples) in [("timeline(50)", timelines), ("calendar_month", calendars)] {
            samples.sort_unstable();
            let median = samples[2];
            eprintln!(
                "10,000 opens, {query}: median {median:?}, min {:?}, max {:?}",
                samples[0], samples[4]
            );
            medians.push((query, median));
        }
        for (query, median) in medians {
            assert!(
                median < limit,
                "{query} median {median:?} must be below {limit:?}"
            );
        }
    }
}
