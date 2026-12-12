use std::sync::{Mutex, OnceLock};

use pdfapp_core::history::{
    HistoryEntry, HistoryError, HistoryFilter, HistoryStore, RecentDocument,
};

static STORE: OnceLock<Mutex<Option<HistoryStore>>> = OnceLock::new();

fn store() -> &'static Mutex<Option<HistoryStore>> {
    STORE.get_or_init(|| Mutex::new(None))
}

fn with_store<T>(
    action: impl FnOnce(&mut HistoryStore) -> Result<T, HistoryError>,
) -> Result<T, String> {
    let mut guard = store().lock().map_err(|e| e.to_string())?;
    let history = guard
        .as_mut()
        .ok_or_else(|| "history is not open".to_owned())?;
    action(history).map_err(|e| e.to_string())
}

pub fn history_open(db_path: String) -> Result<(), String> {
    let mut guard = store().lock().map_err(|e| e.to_string())?;
    *guard = Some(HistoryStore::open(db_path).map_err(|e| e.to_string())?);
    Ok(())
}

pub struct HistoryEntryDto {
    pub open_id: i64,
    pub doc_key: String,
    pub display_name: String,
    pub opened_ms: i64,
    pub utc_offset_minutes: i32,
    pub favorite: bool,
    pub last_known_path_hint: Option<String>,
}

impl From<HistoryEntry> for HistoryEntryDto {
    fn from(value: HistoryEntry) -> Self {
        Self {
            open_id: value.open_id,
            doc_key: value.doc_key,
            display_name: value.display_name,
            opened_ms: value.opened_ms,
            utc_offset_minutes: value.utc_offset_minutes,
            favorite: value.favorite,
            last_known_path_hint: value.last_known_path_hint,
        }
    }
}

pub struct RecentDocumentDto {
    pub doc_key: String,
    pub display_name: String,
    pub last_known_path_hint: Option<String>,
    pub page_count: Option<u32>,
    pub favorite: bool,
    pub last_page: u32,
    pub last_zoom: f64,
    pub last_opened_ms: i64,
}

impl From<RecentDocument> for RecentDocumentDto {
    fn from(value: RecentDocument) -> Self {
        Self {
            doc_key: value.doc_key,
            display_name: value.display_name,
            last_known_path_hint: value.last_known_path_hint,
            page_count: value.page_count,
            favorite: value.favorite,
            last_page: value.last_page,
            last_zoom: value.last_zoom,
            last_opened_ms: value.last_opened_ms,
        }
    }
}

pub struct CalendarDay {
    pub day: u32,
    pub count: u64,
}

pub struct ReadingPosition {
    pub page: u32,
    pub zoom: f64,
}

fn entries(rows: Vec<HistoryEntry>) -> Vec<HistoryEntryDto> {
    rows.into_iter().map(Into::into).collect()
}

pub struct HistoryRelocation {
    pub old_key: String,
    pub new_key: String,
    pub display_name: String,
    pub path_hint: String,
}

pub fn history_relocate_documents(changes: Vec<HistoryRelocation>) -> Result<(), String> {
    let changes: Vec<_> = changes
        .into_iter()
        .map(|change| {
            (
                change.old_key,
                change.new_key,
                change.display_name,
                change.path_hint,
            )
        })
        .collect();
    with_store(|history| history.relocate_documents(&changes))
}

pub fn history_record_open(
    doc_key: String,
    display_name: String,
    path_hint: Option<String>,
    now_ms: i64,
    utc_offset_min: i32,
) -> Result<Option<i64>, String> {
    with_store(|history| {
        history.record_open(
            &doc_key,
            &display_name,
            path_hint.as_deref(),
            now_ms,
            utc_offset_min,
        )
    })
}

pub fn history_record_close(
    open_id: i64,
    now_ms: i64,
    last_page: u32,
    last_zoom: f64,
) -> Result<(), String> {
    with_store(|history| history.record_close(open_id, now_ms, last_page, last_zoom))
}

pub fn history_save_position(open_id: i64, last_page: u32, last_zoom: f64) -> Result<(), String> {
    with_store(|history| history.save_position(open_id, last_page, last_zoom))
}

pub fn history_reading_position(doc_key: String) -> Result<Option<ReadingPosition>, String> {
    with_store(|history| {
        history
            .reading_position(&doc_key)
            .map(|position| position.map(|(page, zoom)| ReadingPosition { page, zoom }))
    })
}

pub fn history_timeline(limit: u32) -> Result<Vec<HistoryEntryDto>, String> {
    with_store(|history| history.timeline(None, limit).map(entries))
}

pub fn history_timeline_after(
    open_id: i64,
    opened_ms: i64,
    limit: u32,
) -> Result<Vec<HistoryEntryDto>, String> {
    with_store(|history| {
        history
            .timeline_after_key(opened_ms, open_id, limit)
            .map(entries)
    })
}

pub fn history_calendar_month(year: i32, month: u32) -> Result<Vec<CalendarDay>, String> {
    with_store(|history| {
        history.calendar_month(year, month).map(|days| {
            days.into_iter()
                .map(|(day, count)| CalendarDay { day, count })
                .collect()
        })
    })
}

pub fn history_entries_on_day(
    year: i32,
    month: u32,
    day: u32,
) -> Result<Vec<HistoryEntryDto>, String> {
    with_store(|history| history.entries_on_day(year, month, day).map(entries))
}

pub fn history_search(
    query: String,
    favorites_only: bool,
    from_ms: Option<i64>,
    to_ms: Option<i64>,
    limit: u32,
) -> Result<Vec<HistoryEntryDto>, String> {
    with_store(|history| {
        history
            .search(
                &query,
                HistoryFilter {
                    favorites_only,
                    from_ms,
                    to_ms,
                },
                limit,
            )
            .map(entries)
    })
}

pub fn history_recent_documents(limit: u32) -> Result<Vec<RecentDocumentDto>, String> {
    with_store(|history| {
        history
            .recent_documents(limit)
            .map(|docs| docs.into_iter().map(Into::into).collect())
    })
}

pub fn history_set_favorite(doc_key: String, favorite: bool) -> Result<(), String> {
    with_store(|history| history.set_favorite(&doc_key, favorite))
}

pub fn history_delete_open(open_id: i64) -> Result<(), String> {
    with_store(|history| history.delete_open(open_id))
}

pub fn history_delete_document(doc_key: String) -> Result<(), String> {
    with_store(|history| history.delete_document_history(&doc_key))
}

pub fn history_delete_range(from_ms: i64, to_ms: i64) -> Result<(), String> {
    with_store(|history| history.delete_range(from_ms, to_ms))
}

pub fn history_clear_all() -> Result<(), String> {
    with_store(HistoryStore::clear_all)
}

pub fn history_set_recording_enabled(enabled: bool) -> Result<(), String> {
    with_store(|history| history.set_recording_enabled(enabled))
}

pub fn history_recording_enabled() -> Result<bool, String> {
    with_store(|history| history.recording_enabled())
}

pub fn history_set_retention_days(days: Option<u32>) -> Result<(), String> {
    with_store(|history| history.set_retention_days(days))
}

pub fn history_retention_days() -> Result<Option<u32>, String> {
    with_store(|history| history.retention_days())
}

pub fn history_apply_retention(now_ms: i64) -> Result<u64, String> {
    with_store(|history| history.apply_retention(now_ms).map(|count| count as u64))
}

pub struct BookmarkDto {
    pub id: i64,
    pub doc_key: String,
    pub page: u32,
    pub name: String,
    pub created_ms: i64,
    pub display_name: Option<String>,
}

impl From<pdfapp_core::history::Bookmark> for BookmarkDto {
    fn from(value: pdfapp_core::history::Bookmark) -> Self {
        Self {
            id: value.id,
            doc_key: value.doc_key,
            page: value.page,
            name: value.name,
            created_ms: value.created_ms,
            display_name: value.display_name,
        }
    }
}

pub fn bookmark_add(
    doc_key: String,
    page: u32,
    name: String,
    created_ms: i64,
) -> Result<i64, String> {
    with_store(|history| history.add_bookmark(&doc_key, page, &name, created_ms))
}

pub fn bookmark_rename(id: i64, name: String) -> Result<(), String> {
    with_store(|history| history.rename_bookmark(id, &name))
}

pub fn bookmark_delete(id: i64) -> Result<(), String> {
    with_store(|history| history.delete_bookmark(id))
}

pub fn bookmark_list(doc_key: Option<String>) -> Result<Vec<BookmarkDto>, String> {
    with_store(|history| {
        history
            .list_bookmarks(doc_key.as_deref())
            .map(|rows| rows.into_iter().map(Into::into).collect())
    })
}
