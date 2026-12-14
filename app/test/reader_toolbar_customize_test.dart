import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/home/reader_toolbar_layout.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/ui/reader_toolbar.dart';

class _Reader extends ChangeNotifier implements ReaderActions {
  @override
  int page = 1;
  @override
  int pageCount = 5;

  @override
  bool get hasMatches => false;
  @override
  String matchCount(AppLocalizations l10n) => '0件';
  @override
  Future<void> goToPage(int page) async {
    this.page = page;
    notifyListeners();
  }

  @override
  void search(String query) {}
  @override
  Future<void> moveMatch({required bool forward}) async {}
  @override
  Future<List<ReaderOutlineEntry>> loadOutline() async => [];
  @override
  Widget thumbnail(int page) => Text('$page');
}

void main() {
  test('toolbar order and visibility persist through JSON settings', () async {
    final directory = await Directory.systemTemp.createTemp('toolbar-settings');
    addTearDown(() => directory.delete(recursive: true));
    final store = JsonSettingsStore(File('${directory.path}/settings.json'));
    final layout = ReaderToolbarLayout.defaults
        .move(3, 0)
        .setVisible(ReaderToolbarItem.search, false);

    await store.saveReaderToolbarLayout(layout);
    final restored = await JsonSettingsStore(
      File('${directory.path}/settings.json'),
    ).loadReaderToolbarLayout();

    expect(restored.items, layout.items);
    expect(restored.visibleItems, layout.visibleItems);
  });

  test('unknown IDs are ignored and missing new IDs use default positions', () {
    final layout = ReaderToolbarLayout.fromJson([
      {'id': 'search', 'visible': false},
      {'id': 'futureAction', 'visible': true},
      {'id': 'thumbnails', 'visible': true},
    ]);

    expect(layout.items, ReaderToolbarLayout.defaults.items);
    expect(layout.visibleItems, contains(ReaderToolbarItem.thumbnails));
    expect(layout.visibleItems, isNot(contains(ReaderToolbarItem.search)));
  });

  test('invalid toolbar settings fall back to defaults', () async {
    final directory = await Directory.systemTemp.createTemp('toolbar-invalid');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/settings.json.toolbar.json');
    await file.writeAsString('{invalid');

    final restored = await JsonSettingsStore(
      File('${directory.path}/settings.json'),
    ).loadReaderToolbarLayout();
    expect(restored.items, ReaderToolbarLayout.defaults.items);
    expect(restored.visibleItems, ReaderToolbarLayout.defaults.visibleItems);
  });

  testWidgets('hidden actions remain available from the reader menu', (
    tester,
  ) async {
    final settings = InMemorySettingsStore();
    final layout = ReaderToolbarLayout.defaults.setVisible(
      ReaderToolbarItem.search,
      false,
    );
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ReaderToolbar(
            reader: _Reader(),
            settings: settings,
            toolbarLayout: layout,
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('リーダーメニュー'));
    await tester.pumpAndSettle();
    expect(find.text('テキスト検索'), findsOneWidget);
    await tester.tap(find.text('テキスト検索'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsOneWidget);
  });

  testWidgets('reordering and reset update the toolbar immediately', (
    tester,
  ) async {
    final settings = InMemorySettingsStore();
    final reader = _Reader();
    var layout = ReaderToolbarLayout.defaults;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, setState) => ReaderToolbar(
              reader: reader,
              settings: settings,
              toolbarLayout: layout,
              onToolbarLayoutChanged: (next) => setState(() => layout = next),
            ),
          ),
        ),
      ),
    );

    await tester.tap(find.byTooltip('リーダーメニュー'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ツールバーをカスタマイズ'));
    await tester.pumpAndSettle();
    tester
        .widget<ReorderableListView>(find.byType(ReorderableListView))
        .onReorderItem!(1, 0);
    await tester.pumpAndSettle();
    expect(
      (await settings.loadReaderToolbarLayout()).items.first,
      ReaderToolbarItem.search,
    );
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();

    expect(
      tester.getTopLeft(find.byTooltip('テキスト検索')).dx,
      lessThan(tester.getTopLeft(find.text('1 / 5')).dx),
    );
    await tester.tap(find.byTooltip('リーダーメニュー'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ツールバーをカスタマイズ'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('初期状態に戻す'));
    await tester.pumpAndSettle();
    expect(
      (await settings.loadReaderToolbarLayout()).items,
      ReaderToolbarLayout.defaults.items,
    );
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.text('1 / 5')).dx,
      lessThan(tester.getTopLeft(find.byTooltip('テキスト検索')).dx),
    );
  });

  testWidgets('toolbar and customization fit 320dp at text scale 1.3', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final settings = InMemorySettingsStore();
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: TextScaler.linear(1.3)),
          child: child!,
        ),
        home: Scaffold(
          body: ReaderToolbar(reader: _Reader(), settings: settings),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    await tester.tap(find.byTooltip('リーダーメニュー'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ツールバーをカスタマイズ'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.bySemanticsLabel('テキスト検索をツールバーに表示'), findsOneWidget);
    expect(find.bySemanticsLabel('テキスト検索を並べ替え'), findsOneWidget);
  });
}
