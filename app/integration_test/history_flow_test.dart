import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/history_page.dart';
import 'package:pdf_no_app/history/history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';

import 'acceptance_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initRust);

  testWidgets('SQLite history renders in the timeline and calendar', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp('history-flow');
    final dbPath = '${directory.path}/history.sqlite3';
    addTearDown(() => directory.delete(recursive: true));
    const history = RustHistoryRepository();
    final now = DateTime.utc(2026, 12, 8, 23);
    await history.open(dbPath);
    final id = await history.recordOpen(
      docKey: 'file:///test.pdf',
      displayName: '履歴の確認.pdf',
      nowMs: now.millisecondsSinceEpoch,
      utcOffsetMin: 540,
    );
    expect(id, isNotNull);
    await history.recordClose(
      openId: id!,
      nowMs: now.millisecondsSinceEpoch + 600,
      lastPage: 3,
      lastZoom: 1,
    );
    final position = await history.readingPosition(docKey: 'file:///test.pdf');
    expect(position?.page, 3);
    expect((await history.timeline(limit: 10)).single.openId, id);
    final days = await history.calendarMonth(year: 2026, month: 12);
    expect(days.single.day, 9);
    expect(days.single.count, 1);
    expect(
      (await history.entriesOnDay(year: 2026, month: 12, day: 9)).single.openId,
      id,
    );

    String? opened;
    await bounded(
      tester.pumpWidget(
        MaterialApp(
          locale: const Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: HistoryPage(
            services: AppServices(
              history: history,
              fileAccess: FakeFileAccess(),
              settings: InMemorySettingsStore(),
              clock: () => now,
            ),
            onOpen: (document) async => opened = document.documentKey,
          ),
        ),
      ),
      'mount history page',
    );
    final entry = find.text('履歴の確認.pdf');
    await waitFor(tester, entry);
    expect(find.text('2026年12月9日'), findsOneWidget);
    final screenshot = await screenshots(tester);
    await screenshot('history-timeline');

    await tap(tester, find.text('カレンダー'));
    final day = find.byKey(const ValueKey('calendar-day-9'));
    await waitFor(
      tester,
      find.descendant(of: day, matching: find.widgetWithText(Badge, '1')),
    );
    // タブ切替のアニメーション中は日付セルが画面外にあるため、タップ可能になるまで待つ。
    await waitFor(tester, day.hitTestable());
    await tap(tester, day.hitTestable());
    final calendarList = find.byKey(const PageStorageKey('history-calendar'));
    // On iPad the list can contain nested scrollables (for example a
    // horizontally scrolling row), so pick the outermost one: the list itself.
    final scrollable = find
        .descendant(of: calendarList, matching: find.byType(Scrollable))
        .first;
    final calendarEntry = find
        .descendant(of: calendarList, matching: entry)
        .hitTestable();
    expect(
      await pumpUntil(tester, 'calendar day entry visible', () {
        if (calendarEntry.evaluate().isNotEmpty) return true;
        if (scrollable.evaluate().isNotEmpty) {
          final position = tester.state<ScrollableState>(scrollable).position;
          if (position.hasContentDimensions && position.extentAfter > 0) {
            position.jumpTo(position.maxScrollExtent);
          }
        }
        return false;
      }),
      isTrue,
    );
    await screenshot('history-calendar');
    await tap(tester, calendarEntry);
    expect(
      await pumpUntil(
        tester,
        'calendar entry opened',
        () => opened == 'file:///test.pdf',
      ),
      isTrue,
    );
  });
}
