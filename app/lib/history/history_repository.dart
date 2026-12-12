import '../src/rust/api/history_api.dart' as ffi;
import '../platform/file_access.dart';

class HistoryEntry {
  const HistoryEntry({
    required this.openId,
    required this.docKey,
    required this.displayName,
    required this.openedMs,
    required this.utcOffsetMinutes,
    required this.favorite,
    this.lastKnownPathHint,
  });
  final int openId;
  final String docKey;
  final String displayName;
  final int openedMs;
  final int utcOffsetMinutes;
  final bool favorite;
  final String? lastKnownPathHint;

  DateTime get localTime => DateTime.fromMillisecondsSinceEpoch(
    openedMs,
    isUtc: true,
  ).add(Duration(minutes: utcOffsetMinutes));
}

class RecentDocument {
  const RecentDocument({
    required this.docKey,
    required this.displayName,
    this.lastKnownPathHint,
    this.pageCount,
    required this.favorite,
    required this.lastPage,
    required this.lastZoom,
    required this.lastOpenedMs,
  });
  final String docKey;
  final String displayName;
  final String? lastKnownPathHint;
  final int? pageCount;
  final bool favorite;
  final int lastPage;
  final double lastZoom;
  final int lastOpenedMs;
}

class CalendarDay {
  const CalendarDay({required this.day, required this.count});
  final int day;
  final int count;
}

class ReadingPosition {
  const ReadingPosition({required this.page, required this.zoom});
  final int page;
  final double zoom;
}

abstract interface class HistoryRepository {
  Future<void> relocateDocuments(Map<String, PickedDocument> documents);
  Future<void> savePosition({
    required int openId,
    required int lastPage,
    required double lastZoom,
  });
  Future<void> open(String dbPath);
  Future<int?> recordOpen({
    required String docKey,
    required String displayName,
    String? pathHint,
    required int nowMs,
    required int utcOffsetMin,
  });
  Future<void> recordClose({
    required int openId,
    required int nowMs,
    required int lastPage,
    required double lastZoom,
  });
  Future<ReadingPosition?> readingPosition({required String docKey});
  Future<List<HistoryEntry>> timeline({required int limit});
  Future<List<HistoryEntry>> timelineAfter({
    required int openId,
    required int openedMs,
    required int limit,
  });
  Future<List<CalendarDay>> calendarMonth({
    required int year,
    required int month,
  });
  Future<List<HistoryEntry>> entriesOnDay({
    required int year,
    required int month,
    required int day,
  });
  Future<List<HistoryEntry>> search({
    required String query,
    required bool favoritesOnly,
    int? fromMs,
    int? toMs,
    required int limit,
  });
  Future<List<RecentDocument>> recentDocuments({required int limit});
  Future<void> setFavorite({required String docKey, required bool favorite});
  Future<void> deleteOpen({required int openId});
  Future<void> deleteDocument({required String docKey});
  Future<void> deleteRange({required int fromMs, required int toMs});
  Future<void> clearAll();
  Future<void> setRecordingEnabled({required bool enabled});
  Future<bool> recordingEnabled();
  Future<void> setRetentionDays({int? days});
  Future<int?> retentionDays();
  Future<int> applyRetention({required int nowMs});
}

class RustHistoryRepository implements HistoryRepository {
  @override
  Future<void> savePosition({
    required int openId,
    required int lastPage,
    required double lastZoom,
  }) => ffi.historySavePosition(
    openId: openId,
    lastPage: lastPage,
    lastZoom: lastZoom,
  );

  const RustHistoryRepository();

  @override
  Future<void> relocateDocuments(Map<String, PickedDocument> documents) =>
      ffi.historyRelocateDocuments(
        changes: [
          for (final MapEntry(key: key, value: document) in documents.entries)
            ffi.HistoryRelocation(
              oldKey: key,
              newKey: document.documentKey,
              displayName: document.displayName,
              pathHint: Uri.parse(document.documentKey).toFilePath(),
            ),
        ],
      );

  @override
  Future<void> open(String dbPath) => ffi.historyOpen(dbPath: dbPath);

  @override
  Future<int?> recordOpen({
    required String docKey,
    required String displayName,
    String? pathHint,
    required int nowMs,
    required int utcOffsetMin,
  }) => ffi.historyRecordOpen(
    docKey: docKey,
    displayName: displayName,
    pathHint: pathHint,
    nowMs: nowMs,
    utcOffsetMin: utcOffsetMin,
  );

  @override
  Future<void> recordClose({
    required int openId,
    required int nowMs,
    required int lastPage,
    required double lastZoom,
  }) => ffi.historyRecordClose(
    openId: openId,
    nowMs: nowMs,
    lastPage: lastPage,
    lastZoom: lastZoom,
  );

  @override
  Future<ReadingPosition?> readingPosition({required String docKey}) async {
    final row = await ffi.historyReadingPosition(docKey: docKey);
    return row == null ? null : ReadingPosition(page: row.page, zoom: row.zoom);
  }

  @override
  Future<List<HistoryEntry>> timeline({required int limit}) async =>
      (await ffi.historyTimeline(limit: limit))
          .map(
            (row) => HistoryEntry(
              openId: row.openId,
              docKey: row.docKey,
              displayName: row.displayName,
              openedMs: row.openedMs,
              utcOffsetMinutes: row.utcOffsetMinutes,
              favorite: row.favorite,
              lastKnownPathHint: row.lastKnownPathHint,
            ),
          )
          .toList();

  @override
  Future<List<HistoryEntry>> timelineAfter({
    required int openId,
    required int openedMs,
    required int limit,
  }) async =>
      (await ffi.historyTimelineAfter(
            openId: openId,
            openedMs: openedMs,
            limit: limit,
          ))
          .map(
            (row) => HistoryEntry(
              openId: row.openId,
              docKey: row.docKey,
              displayName: row.displayName,
              openedMs: row.openedMs,
              utcOffsetMinutes: row.utcOffsetMinutes,
              favorite: row.favorite,
              lastKnownPathHint: row.lastKnownPathHint,
            ),
          )
          .toList();

  @override
  Future<List<CalendarDay>> calendarMonth({
    required int year,
    required int month,
  }) async => (await ffi.historyCalendarMonth(
    year: year,
    month: month,
  )).map((row) => CalendarDay(day: row.day, count: row.count)).toList();

  @override
  Future<List<HistoryEntry>> entriesOnDay({
    required int year,
    required int month,
    required int day,
  }) async =>
      (await ffi.historyEntriesOnDay(year: year, month: month, day: day))
          .map(
            (row) => HistoryEntry(
              openId: row.openId,
              docKey: row.docKey,
              displayName: row.displayName,
              openedMs: row.openedMs,
              utcOffsetMinutes: row.utcOffsetMinutes,
              favorite: row.favorite,
              lastKnownPathHint: row.lastKnownPathHint,
            ),
          )
          .toList();

  @override
  Future<List<HistoryEntry>> search({
    required String query,
    required bool favoritesOnly,
    int? fromMs,
    int? toMs,
    required int limit,
  }) async =>
      (await ffi.historySearch(
            query: query,
            favoritesOnly: favoritesOnly,
            fromMs: fromMs,
            toMs: toMs,
            limit: limit,
          ))
          .map(
            (row) => HistoryEntry(
              openId: row.openId,
              docKey: row.docKey,
              displayName: row.displayName,
              openedMs: row.openedMs,
              utcOffsetMinutes: row.utcOffsetMinutes,
              favorite: row.favorite,
              lastKnownPathHint: row.lastKnownPathHint,
            ),
          )
          .toList();

  @override
  Future<List<RecentDocument>> recentDocuments({required int limit}) async =>
      (await ffi.historyRecentDocuments(limit: limit))
          .map(
            (row) => RecentDocument(
              docKey: row.docKey,
              displayName: row.displayName,
              lastKnownPathHint: row.lastKnownPathHint,
              pageCount: row.pageCount,
              favorite: row.favorite,
              lastPage: row.lastPage,
              lastZoom: row.lastZoom,
              lastOpenedMs: row.lastOpenedMs,
            ),
          )
          .toList();

  @override
  Future<void> setFavorite({required String docKey, required bool favorite}) =>
      ffi.historySetFavorite(docKey: docKey, favorite: favorite);

  @override
  Future<void> deleteOpen({required int openId}) =>
      ffi.historyDeleteOpen(openId: openId);

  @override
  Future<void> deleteDocument({required String docKey}) =>
      ffi.historyDeleteDocument(docKey: docKey);

  @override
  Future<void> deleteRange({required int fromMs, required int toMs}) =>
      ffi.historyDeleteRange(fromMs: fromMs, toMs: toMs);

  @override
  Future<void> clearAll() => ffi.historyClearAll();

  @override
  Future<void> setRecordingEnabled({required bool enabled}) =>
      ffi.historySetRecordingEnabled(enabled: enabled);

  @override
  Future<bool> recordingEnabled() => ffi.historyRecordingEnabled();

  @override
  Future<void> setRetentionDays({int? days}) =>
      ffi.historySetRetentionDays(days: days);

  @override
  Future<int?> retentionDays() => ffi.historyRetentionDays();

  @override
  Future<int> applyRetention({required int nowMs}) =>
      ffi.historyApplyRetention(nowMs: nowMs);
}
