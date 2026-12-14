import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/ui/reader_toolbar.dart';

class _Reader extends ChangeNotifier implements ReaderActions {
  @override
  int page = 1;
  @override
  int pageCount = 300;
  String query = '';
  bool? movedForward;
  final builtThumbnails = <int>{};
  List<ReaderOutlineEntry> outline = [];

  @override
  Future<void> goToPage(int page) async {
    this.page = page;
    notifyListeners();
  }

  @override
  bool get hasMatches => query.isNotEmpty;

  @override
  String matchCount(AppLocalizations l10n) => hasMatches ? '1 / 2 件' : '0件';

  @override
  void search(String query) {
    this.query = query;
    notifyListeners();
  }

  @override
  Future<void> moveMatch({required bool forward}) async {
    movedForward = forward;
  }

  @override
  Future<List<ReaderOutlineEntry>> loadOutline() async => outline;

  @override
  Widget thumbnail(int page) {
    builtThumbnails.add(page);
    return Text('プレビュー $page');
  }
}

void main() {
  for (final locale in const [Locale('en'), Locale('ja')]) {
    testWidgets('localized reader toolbar fits at 360dp ($locale)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final reader = _Reader();
      addTearDown(reader.dispose);
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: ReaderToolbar(reader: reader)),
        ),
      );
      final ja = locale.languageCode == 'ja';
      expect(find.text('1 / 300'), findsOneWidget);
      expect(find.byTooltip(ja ? 'ページに移動' : 'Go to page'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  late _Reader reader;
  setUp(() => reader = _Reader());

  Future<void> showToolbar(WidgetTester tester) => tester.pumpWidget(
    MaterialApp(
      locale: Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: ReaderToolbar(reader: reader)),
    ),
  );

  testWidgets(
    'overflow menu shows the active page layout and selects another',
    (tester) async {
      PageLayoutMode? selected;
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: ReaderToolbar(
              reader: reader,
              pageLayout: PageLayoutMode.spread,
              onPageLayoutChanged: (mode) {
                selected = mode;
              },
            ),
          ),
        ),
      );
      await tester.tap(find.byTooltip('リーダーメニュー'));
      await tester.pumpAndSettle();
      expect(find.text('表示: 1ページ'), findsOneWidget);
      final spread = find.ancestor(
        of: find.text('表示: 見開き'),
        matching: find.byWidgetPredicate(
          (widget) => widget is CheckedPopupMenuItem && widget.checked,
        ),
      );
      expect(spread, findsOneWidget);
      await tester.tap(find.text('表示: 見開き（表紙単独）'));
      await tester.pumpAndSettle();
      expect(selected, PageLayoutMode.spreadCover);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  for (final mode in PageLayoutMode.values) {
    testWidgets('binding direction menu follows ${mode.name} mode', (
      tester,
    ) async {
      final settings = InMemorySettingsStore();
      const documentKey = 'file:///first.pdf';
      var direction = BindingDirection.leftToRight;
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) => ReaderToolbar(
                reader: reader,
                pageLayout: mode,
                onPageLayoutChanged: (_) {},
                bindingDirection: direction,
                onBindingDirectionChanged: (next) async {
                  await settings.saveDocumentBindingDirection(
                    documentKey,
                    next,
                  );
                  setState(() {
                    direction = next;
                  });
                },
              ),
            ),
          ),
        ),
      );
      final menu = find.byTooltip('リーダーメニュー');
      final left = find.text('綴じ方向: 左綴じ');
      final right = find.text('綴じ方向: 右綴じ');
      final checked = find.byWidgetPredicate(
        (widget) => widget is CheckedPopupMenuItem && widget.checked,
      );
      await tester.tap(menu);
      await tester.pumpAndSettle();
      if (mode == PageLayoutMode.single) {
        expect(left, findsNothing);
        expect(right, findsNothing);
        return;
      }
      expect(find.ancestor(of: left, matching: checked), findsOneWidget);
      await tester.tap(right);
      await tester.pumpAndSettle();
      expect(direction, BindingDirection.rightToLeft);
      expect(
        await settings.loadDocumentBindingDirection(documentKey),
        BindingDirection.rightToLeft,
      );

      await tester.tap(menu);
      await tester.pumpAndSettle();
      expect(find.ancestor(of: right, matching: checked), findsOneWidget);
    }, timeout: const Timeout(Duration(seconds: 60)));
  }

  testWidgets('page indicator stays visible at 375 x 667 during search', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(375, 667));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    reader.pageCount = 3;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: ReaderToolbar(reader: reader, onPageLayoutChanged: (_) {}),
        ),
      ),
    );

    expect(find.text('1 / 3').hitTestable(), findsOneWidget);
    await tester.tap(find.byTooltip('テキスト検索'));
    await tester.pumpAndSettle();

    await reader.goToPage(2);
    await tester.pump();
    expect(find.text('2 / 3').hitTestable(), findsOneWidget);

    await tester.tap(find.byTooltip('検索を閉じる'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3').hitTestable(), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('page jump validates input and updates the indicator', (
    tester,
  ) async {
    await showToolbar(tester);
    await tester.tap(find.text('1 / 300'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextFormField), '301');
    await tester.tap(find.text('移動'));
    await tester.pumpAndSettle();
    expect(find.text('ページ番号が範囲外です'), findsOneWidget);
    await tester.enterText(find.byType(TextFormField), '12');
    await tester.tap(find.text('移動'));
    await tester.pumpAndSettle();
    expect(find.text('12 / 300'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('search reports count, moves in both directions and clears', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 640));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await showToolbar(tester);
    await tester.tap(find.byTooltip('テキスト検索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'page 2');
    await tester.pumpAndSettle();
    expect(reader.query, 'page 2');
    expect(find.text('1 / 2 件'), findsOneWidget);
    await tester.tap(find.byTooltip('次の一致'));
    expect(reader.movedForward, isTrue);
    await tester.tap(find.byTooltip('前の一致'));
    expect(reader.movedForward, isFalse);
    await tester.tap(find.byTooltip('検索を閉じる'));
    await tester.pumpAndSettle();
    expect(reader.query, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('outline shows empty state and navigates nested entries', (
    tester,
  ) async {
    await showToolbar(tester);
    await tester.tap(find.byTooltip('目次'));
    await tester.pumpAndSettle();
    expect(find.text('目次はありません'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    reader.outline = [
      ReaderOutlineEntry('章', [
        ReaderOutlineEntry('節', [], navigate: () => reader.goToPage(7)),
      ]),
    ];
    await tester.tap(find.byTooltip('目次'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('節'));
    await tester.pumpAndSettle();
    expect(find.text('7 / 300'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('thumbnail grid builds on demand and selects a page', (
    tester,
  ) async {
    await showToolbar(tester);
    await tester.tap(find.byTooltip('サムネイル'));
    await tester.pumpAndSettle();
    expect(reader.builtThumbnails, contains(2));
    expect(reader.builtThumbnails, isNot(contains(300)));
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == '1ページ' &&
            widget.properties.selected == true,
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('プレビュー 2'));
    await tester.pumpAndSettle();
    expect(find.text('2 / 300'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
