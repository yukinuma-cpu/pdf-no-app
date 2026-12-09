import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/history_page.dart';
import 'package:pdf_no_app/history/history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/src/rust/frb_generated.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(RustLib.init);

  testWidgets(
    'SQLite history round trips through Rust and renders in the timeline',
    (tester) async {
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
      final position = await history.readingPosition(
        docKey: 'file:///test.pdf',
      );
      expect(position?.page, 3);
      expect((await history.timeline(limit: 10)).single.openId, id);
      final days = await history.calendarMonth(year: 2026, month: 12);
      expect(days.single.day, 9);
      expect(days.single.count, 1);
      expect(
        (await history.entriesOnDay(
          year: 2026,
          month: 12,
          day: 9,
        )).single.openId,
        id,
      );

      await tester.pumpWidget(
        MaterialApp(
          home: HistoryPage(
            services: AppServices(
              history: history,
              fileAccess: FakeFileAccess(),
              settings: InMemorySettingsStore(),
              clock: () => now,
            ),
            onOpen: (_) async {},
          ),
        ),
      );
      await tester.runAsync(() async {
        // Allow asynchronous native responses to arrive before pumping again.
        await history.timeline(limit: 1);
        await history.calendarMonth(year: 2026, month: 12);
        await Future<void>.delayed(const Duration(milliseconds: 30));
      });
      await tester.pumpAndSettle();
      expect(find.text('2026年12月9日'), findsOneWidget);
      expect(find.text('履歴の確認.pdf'), findsOneWidget);
    },
  );
}
