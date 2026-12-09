import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';

void main() {
  late InMemoryHistoryRepository history;

  setUp(() => history = InMemoryHistoryRepository());

  Future<int> record(String key, String name, int ms, [int offset = 0]) async =>
      (await history.recordOpen(
        docKey: key,
        displayName: name,
        nowMs: ms,
        utcOffsetMin: offset,
      ))!;

  test('orders tied timestamps by id and continues after the cursor', () async {
    final first = await record('a', 'A.pdf', 100);
    final second = await record('b', 'B.pdf', 100);
    final rows = await history.timeline(limit: 1);
    expect(rows.single.openId, second);
    expect(
      (await history.timelineAfter(
        openId: second,
        openedMs: 100,
        limit: 1,
      )).single.openId,
      first,
    );
  });

  test('calendar groups by the stored UTC offset', () async {
    await record('a', 'A.pdf', 0, -300);
    await record('a', 'A.pdf', -1, 540);
    final days = await history.calendarMonth(year: 1969, month: 12);
    expect(days.single.day, 31);
    expect(days.single.count, 1);
    expect(
      await history.entriesOnDay(year: 1970, month: 1, day: 1),
      hasLength(1),
    );
  });

  test(
    'search matches literal case-insensitive name and combines filters',
    () async {
      final id = await record('a', '資料 A%_.pdf', 100);
      await record('b', '資料 AXY.pdf', 110);
      await history.setFavorite(docKey: 'a', favorite: true);
      final rows = await history.search(
        query: 'a%_',
        favoritesOnly: true,
        fromMs: 100,
        toMs: 110,
        limit: 10,
      );
      expect(rows.single.openId, id);
    },
  );

  test('closing saves position once and deleting the last open removes the document', () async {
    final first = await record('a', 'A.pdf', 100);
    final second = await record('a', 'A.pdf', 200);
    await history.recordClose(
      openId: second,
      nowMs: 300,
      lastPage: 4,
      lastZoom: 1.5,
    );
    await history.recordClose(
      openId: second,
      nowMs: 400,
      lastPage: 9,
      lastZoom: 2,
    );
    expect((await history.readingPosition(docKey: 'a'))?.page, 4);
    await history.deleteOpen(openId: second);
    expect((await history.recentDocuments(limit: 8)).single.lastOpenedMs, 100);
    await history.deleteOpen(openId: first);
    expect(await history.readingPosition(docKey: 'a'), isNull);
    expect(await history.recentDocuments(limit: 8), isEmpty);
  });

  test('recording switch and retention preserve the cutoff boundary', () async {
    await record('a', 'A.pdf', -1);
    await record('b', 'B.pdf', 0);
    await history.setRecordingEnabled(enabled: false);
    expect(
      await history.recordOpen(
        docKey: 'c',
        displayName: 'C.pdf',
        nowMs: 1,
        utcOffsetMin: 0,
      ),
      isNull,
    );
    await history.setRetentionDays(days: 1);
    expect(
      await history.applyRetention(
        nowMs: const Duration(days: 1).inMilliseconds,
      ),
      1,
    );
    expect((await history.timeline(limit: 8)).single.docKey, 'b');
    await history.clearAll();
    expect(await history.recordingEnabled(), isFalse);
    expect(await history.retentionDays(), 1);
  });
}
