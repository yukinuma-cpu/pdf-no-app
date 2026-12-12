import '../bookmarks/in_memory_bookmark_repository.dart';
import '../platform/file_access.dart';
import 'history_repository.dart';

class _Document {
  _Document(this.id, this.name, this.hint);

  final int id;
  String name;
  String? hint;
  bool favorite = false;
  ReadingPosition position = const ReadingPosition(page: 0, zoom: 1);
}

class _Open {
  _Open(this.id, this.key, this.ms, this.offset);

  final int id;
  String key;
  final int ms;
  final int offset;
  bool closed = false;
}

class InMemoryHistoryRepository implements HistoryRepository {
  final bookmarks = InMemoryBookmarkRepository();
  final _documents = <String, _Document>{};
  final _opens = <int, _Open>{};
  int _next = 1;
  bool _enabled = true;
  int? _days;

  @override
  Future<void> open(String dbPath) async {}

  @override
  Future<void> relocateDocuments(Map<String, PickedDocument> documents) async {
    for (final entry in documents.entries) {
      if (_documents.containsKey(entry.key) &&
          _documents.containsKey(entry.value.documentKey)) {
        throw StateError('The destination already has a history record.');
      }
    }
    for (final MapEntry(key: key, value: target) in documents.entries) {
      final document = _documents.remove(key);
      if (document != null) {
        document.name = target.displayName;
        document.hint = Uri.parse(target.documentKey).toFilePath();
        _documents[target.documentKey] = document;
      }
      bookmarks.relocateDocument(key, target.documentKey);
    }
    for (final open in _opens.values) {
      open.key = documents[open.key]?.documentKey ?? open.key;
    }
  }

  @override
  Future<int?> recordOpen({
    required String docKey,
    required String displayName,
    String? pathHint,
    required int nowMs,
    required int utcOffsetMin,
  }) async {
    if (!_enabled) return null;
    final id = _next++;
    final doc = _documents.putIfAbsent(
      docKey,
      () => _Document(id, displayName, pathHint),
    );
    doc.name = displayName;
    doc.hint = pathHint ?? doc.hint;
    _opens[id] = _Open(id, docKey, nowMs, utcOffsetMin);
    return id;
  }

  @override
  Future<void> recordClose({
    required int openId,
    required int nowMs,
    required int lastPage,
    required double lastZoom,
  }) async {
    if (!lastZoom.isFinite || lastZoom <= 0) {
      throw ArgumentError.value(lastZoom, 'lastZoom');
    }
    final open = _opens[openId];
    if (open == null || open.closed) return;
    open.closed = true;
    _documents[open.key]!.position = ReadingPosition(
      page: lastPage,
      zoom: lastZoom,
    );
  }

  @override
  Future<void> savePosition({
    required int openId,
    required int lastPage,
    required double lastZoom,
  }) async {
    if (!lastZoom.isFinite || lastZoom <= 0) {
      throw ArgumentError.value(lastZoom, 'lastZoom');
    }
    final open = _opens[openId];
    if (!_enabled || open == null || open.closed) return;
    _documents[open.key]!.position = ReadingPosition(
      page: lastPage,
      zoom: lastZoom,
    );
  }

  @override
  Future<ReadingPosition?> readingPosition({required String docKey}) async =>
      _documents[docKey]?.position;

  List<HistoryEntry> _entries() {
    final opens = _opens.values.toList()
      ..sort(
        (a, b) => a.ms == b.ms ? b.id.compareTo(a.id) : b.ms.compareTo(a.ms),
      );
    return [
      for (final open in opens)
        HistoryEntry(
          openId: open.id,
          docKey: open.key,
          displayName: _documents[open.key]!.name,
          openedMs: open.ms,
          utcOffsetMinutes: open.offset,
          favorite: _documents[open.key]!.favorite,
          lastKnownPathHint: _documents[open.key]!.hint,
        ),
    ];
  }

  @override
  Future<List<HistoryEntry>> timeline({required int limit}) async =>
      _entries().take(limit).toList();

  @override
  Future<List<HistoryEntry>> timelineAfter({
    required int openId,
    required int openedMs,
    required int limit,
  }) async => _entries()
      .where(
        (e) =>
            e.openedMs < openedMs ||
            (e.openedMs == openedMs && e.openId < openId),
      )
      .take(limit)
      .toList();

  @override
  Future<List<CalendarDay>> calendarMonth({
    required int year,
    required int month,
  }) async {
    _checkDate(year, month, 1);
    final counts = <int, int>{};
    for (final entry in _entries()) {
      final date = entry.localTime;
      if (date.year == year && date.month == month) {
        counts.update(date.day, (count) => count + 1, ifAbsent: () => 1);
      }
    }
    return [
      for (final day in counts.keys.toList()..sort())
        CalendarDay(day: day, count: counts[day]!),
    ];
  }

  void _checkDate(int year, int month, int day) {
    final date = DateTime.utc(year, month, day);
    if (date.year != year || date.month != month || date.day != day) {
      throw ArgumentError('invalid calendar date');
    }
  }

  @override
  Future<List<HistoryEntry>> entriesOnDay({
    required int year,
    required int month,
    required int day,
  }) async {
    _checkDate(year, month, day);
    return _entries().where((entry) {
      final date = entry.localTime;
      return date.year == year && date.month == month && date.day == day;
    }).toList();
  }

  @override
  Future<List<HistoryEntry>> search({
    required String query,
    required bool favoritesOnly,
    int? fromMs,
    int? toMs,
    required int limit,
  }) async {
    final lower = query.toLowerCase();
    return _entries()
        .where(
          (e) =>
              (!favoritesOnly || e.favorite) &&
              (fromMs == null || e.openedMs >= fromMs) &&
              (toMs == null || e.openedMs < toMs) &&
              e.displayName.toLowerCase().contains(lower),
        )
        .take(limit)
        .toList();
  }

  @override
  Future<List<RecentDocument>> recentDocuments({required int limit}) async {
    final latest = <String, HistoryEntry>{};
    for (final entry in _entries()) {
      latest.putIfAbsent(entry.docKey, () => entry);
    }
    final entries = latest.values.toList()
      ..sort(
        (a, b) => a.openedMs == b.openedMs
            ? _documents[b.docKey]!.id.compareTo(_documents[a.docKey]!.id)
            : b.openedMs.compareTo(a.openedMs),
      );
    return [
      for (final entry in entries.take(limit))
        RecentDocument(
          docKey: entry.docKey,
          displayName: entry.displayName,
          lastKnownPathHint: entry.lastKnownPathHint,
          favorite: entry.favorite,
          lastPage: _documents[entry.docKey]!.position.page,
          lastZoom: _documents[entry.docKey]!.position.zoom,
          lastOpenedMs: entry.openedMs,
        ),
    ];
  }

  @override
  Future<void> setFavorite({
    required String docKey,
    required bool favorite,
  }) async {
    final doc = _documents[docKey];
    if (doc != null) doc.favorite = favorite;
  }

  int _deleteWhere(bool Function(_Open) matches) {
    final before = _opens.length;
    _opens.removeWhere((_, open) => matches(open));
    final remaining = _opens.values.map((open) => open.key).toSet();
    _documents.removeWhere((key, _) => !remaining.contains(key));
    return before - _opens.length;
  }

  @override
  Future<void> deleteOpen({required int openId}) async =>
      _deleteWhere((o) => o.id == openId);

  @override
  Future<void> deleteDocument({required String docKey}) async {
    _deleteWhere((o) => o.key == docKey);
    bookmarks.deleteByDocument(docKey);
  }

  @override
  Future<void> deleteRange({required int fromMs, required int toMs}) async =>
      _deleteWhere((o) => o.ms >= fromMs && o.ms < toMs);

  @override
  Future<void> clearAll() async {
    _deleteWhere((_) => true);
    bookmarks.clearAll();
  }

  @override
  Future<void> setRecordingEnabled({required bool enabled}) async =>
      _enabled = enabled;

  @override
  Future<bool> recordingEnabled() async => _enabled;

  @override
  Future<void> setRetentionDays({int? days}) async => _days = days;

  @override
  Future<int?> retentionDays() async => _days;

  @override
  Future<int> applyRetention({required int nowMs}) async {
    final days = _days;
    if (days == null) return 0;
    return _deleteWhere(
      (o) => o.ms < nowMs - Duration(days: days).inMilliseconds,
    );
  }
}
