import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/history_page.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';

void main() {
  late InMemoryHistoryRepository history;
  late AppServices services;
  late List<String> opened;

  Future<void> record(String key, String name, int day, [int hour = 12]) async {
    await history.recordOpen(
      docKey: key,
      displayName: name,
      utcOffsetMin: 540,
      nowMs: DateTime.utc(2026, 12, day, hour).millisecondsSinceEpoch,
    );
  }

  setUp(() async {
    history = InMemoryHistoryRepository();
    services = AppServices(
      history: history,
      fileAccess: FakeFileAccess(),
      settings: InMemorySettingsStore(),
      clock: () => DateTime(2026, 12, 9),
    );
    opened = [];
    await record('a', 'Alpha.pdf', 8, 23);
    await record('b', 'Beta.pdf', 9);
    await record('c', 'notes.pdf', 7);
    await history.setFavorite(docKey: 'a', favorite: true);
    await history.setFavorite(docKey: 'c', favorite: true);
  });

  Future<void> showPage(WidgetTester tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HistoryPage(
          services: services,
          onOpen: (document) async => opened.add(document.documentKey),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('timeline groups by stored local date and opens a document', (
    tester,
  ) async {
    await showPage(tester);
    expect(find.text('2026年12月9日'), findsOneWidget);
    expect(find.text('2026年12月7日'), findsOneWidget);
    expect(find.text('2026年12月8日'), findsNothing);
    expect(
      tester.getTopLeft(find.text('Beta.pdf')).dy,
      lessThan(tester.getTopLeft(find.text('Alpha.pdf')).dy),
    );
    await tester.tap(find.text('Alpha.pdf'));
    await tester.pumpAndSettle();
    expect(opened, ['a']);
  });

  testWidgets('calendar count opens the corresponding day list', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await showPage(tester);
    await tester.tap(find.text('カレンダー'));
    await tester.pumpAndSettle();
    final day = find.byKey(const ValueKey('calendar-day-9'));
    expect(
      find.descendant(of: day, matching: find.widgetWithText(Badge, '2')),
      findsOneWidget,
    );
    await tester.tap(day);
    await tester.pumpAndSettle();
    expect(find.text('12月9日の履歴'), findsOneWidget);
    expect(find.text('Alpha.pdf'), findsOneWidget);
    expect(find.text('Beta.pdf'), findsOneWidget);
    expect(find.text('notes.pdf'), findsNothing);
  });

  testWidgets(
    'deletes one row, all rows for a document, and clears after confirmation',
    (tester) async {
      await record('b', 'Beta.pdf', 9, 13);
      await showPage(tester);
      await tester.longPress(find.text('Beta.pdf').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('この履歴を削除'));
      await tester.pumpAndSettle();
      expect(find.text('Beta.pdf'), findsOneWidget);
      await tester.longPress(find.text('Beta.pdf'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('このファイルの履歴をすべて削除'));
      await tester.pumpAndSettle();
      expect(find.text('Beta.pdf'), findsNothing);

      await tester.tap(find.byTooltip('履歴の設定'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('すべて削除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('削除'));
      await tester.pumpAndSettle();
      expect(find.text('履歴がありません'), findsOneWidget);
    },
  );

  testWidgets('case-insensitive search combines with favorites filter', (
    tester,
  ) async {
    await showPage(tester);
    await tester.tap(find.byTooltip('検索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'A.PDF');
    await tester.pumpAndSettle();
    expect(find.text('Alpha.pdf'), findsOneWidget);
    expect(find.text('Beta.pdf'), findsOneWidget);
    expect(find.text('notes.pdf'), findsNothing);
    await tester.tap(find.text('お気に入りのみ'));
    await tester.pumpAndSettle();
    expect(find.text('Alpha.pdf'), findsOneWidget);
    expect(find.text('Beta.pdf'), findsNothing);
  });
}
