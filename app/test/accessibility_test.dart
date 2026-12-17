import 'dart:io';
import 'dart:typed_data' show Float32List;
import 'dart:ui' show SemanticsAction, Tristate;

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/annotations/annotation_geometry.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/conversion/image_pdf_page.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/editor/page_history.dart';
import 'package:pdf_no_app/editor/page_organizer.dart';
import 'package:pdf_no_app/forms/form_store.dart';
import 'package:pdf_no_app/forms/forms_page.dart';
import 'package:pdf_no_app/history/history_page.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/home_customize_page.dart';
import 'package:pdf_no_app/home/home_layout.dart';
import 'package:pdf_no_app/home/reader_toolbar_customize_page.dart';
import 'package:pdf_no_app/home/reader_toolbar_layout.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/library/library_page.dart';
import 'package:pdf_no_app/library/library_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/purchase/purchase_controller.dart';
import 'package:pdf_no_app/purchase/purchase_gateway.dart';
import 'package:pdf_no_app/purchase/purchase_page.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';
import 'package:pdf_no_app/src/rust/api/forms_api.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/ui/reader_toolbar.dart';
import 'package:pdf_no_app/ui/workspace_view.dart';
import 'package:pdf_no_app/workspace/workspace.dart';

const _timeout = Timeout(Duration(seconds: 60));

void _setViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(320, 480);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<void> _show(
  WidgetTester tester,
  Widget page, {
  Brightness brightness = Brightness.light,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF2F6FDE),
        brightness: brightness,
        platform: TargetPlatform.android,
        useMaterial3: true,
      ),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: const TextScaler.linear(2)),
        child: child!,
      ),
      home: page,
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _check(WidgetTester tester) async {
  expect(tester.takeException(), isNull);
  await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
  await expectLater(tester, meetsGuideline(iOSTapTargetGuideline));
  await expectLater(tester, meetsGuideline(labeledTapTargetGuideline));
  await expectLater(tester, meetsGuideline(textContrastGuideline));
}

AppServices _services() => AppServices(
  history: InMemoryHistoryRepository(),
  fileAccess: FakeFileAccess(),
  settings: InMemorySettingsStore(),
  clock: () => DateTime(2026, 12, 9),
);

Future<void> _moveDown(WidgetTester tester, Finder item) async {
  final label = WidgetsLocalizations.of(tester.element(item)).reorderItemDown;
  final action = CustomSemanticsAction(label: label);
  final semantics = find.ancestor(
    of: item,
    matching: find.byWidgetPredicate(
      (widget) =>
          widget is Semantics &&
          (widget.properties.customSemanticsActions?.containsKey(action) ??
              false),
    ),
  );
  expect(semantics, findsOneWidget);
  final node = tester.getSemantics(semantics);
  node.owner!.performAction(
    node.id,
    SemanticsAction.customAction,
    CustomSemanticsAction.getIdentifier(action),
  );
  await tester.pumpAndSettle();
}

// testWidgets enables semantics and disposes its handle before verification.
void main() {
  // The workspace starts pdfrx, which asks path_provider for a cache folder.
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          (call) async => Directory.systemTemp.path,
        );
  });
  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          const MethodChannel('plugins.flutter.io/path_provider'),
          null,
        );
  });

  testWidgets('home and compact action menu at 320dp and 200%', (tester) async {
    _setViewport(tester);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);
    await _show(
      tester,
      HomePage(
        services: _services(),
        display: display,
        onDisplayChanged: (_) async {},
      ),
    );
    expect(find.text('PDFを開く（複数選択可）').hitTestable(), findsOneWidget);
    await _check(tester);
    await tester.tap(find.byTooltip('その他'));
    await tester.pumpAndSettle();
    expect(find.text('PDFを結合').hitTestable(), findsOneWidget);
    expect(find.text('白紙の PDF を作成').hitTestable(), findsOneWidget);
    await _check(tester);
  }, timeout: _timeout);

  testWidgets('workspace tabs and display settings at 320dp and 200%', (
    tester,
  ) async {
    _setViewport(tester);
    final services = _services();
    final access = services.fileAccess as FakeFileAccess;
    final ids = counterIdGen();
    final documents = WorkspaceDocuments(services);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);
    final uri = Uri.file(
      Platform.isWindows ? 'C:/test/sample.pdf' : '/test/sample.pdf',
    );
    access.files[uri.toFilePath()] = Uint8List(0);
    final workspace = await documents.open(
      Workspace.empty(ids),
      PickedDocument(
        documentKey: uri.toString(),
        displayName: 'long-document-name-for-the-workspace-tab.pdf',
      ),
      ids,
      restore: false,
    );
    await _show(
      tester,
      WorkspacePage(
        initial: workspace,
        ids: ids,
        documents: documents,
        display: display,
        onChanged: (_) {},
        onDisplayChanged: (_) async {},
        readPdfDirection: ({required path}) async => null,
        // Keep the tab chrome mounted without starting PDFium.
        openPdf: (_, _) async => throw const FormatException('test PDF'),
      ),
    );
    final tabs = find.byTooltip('開いているタブ（1）');
    expect(tabs.hitTestable(), findsOneWidget);
    await _check(tester);
    await tester.tap(tabs);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(Drawer),
        matching: find.text('long-document-name-for-the-workspace-tab.pdf'),
      ),
      findsOneWidget,
    );
    final closeTab = find.byTooltip('タブを閉じる');
    expect(closeTab.hitTestable(), findsOneWidget);
    await _check(tester);
    Navigator.of(tester.element(find.byType(Drawer))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('ワークスペースの表示と操作'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('表示設定'));
    await tester.tap(find.text('表示設定'));
    await tester.pumpAndSettle();
    expect(find.text('ページ色を反転').hitTestable(), findsOneWidget);
    await _check(tester);
    Navigator.of(tester.element(find.text('ページ色を反転'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(tabs);
    await tester.pumpAndSettle();
    await tester.tap(closeTab.hitTestable());
    await tester.pumpAndSettle();
    expect(find.byTooltip('開いているタブ（0）'), findsOneWidget);
  }, timeout: _timeout);

  testWidgets('reader controls at 320dp and 200% in dark mode', (tester) async {
    _setViewport(tester);
    final reader = _Reader();
    addTearDown(reader.dispose);
    await _show(
      tester,
      Scaffold(body: ReaderToolbar(reader: reader)),
      brightness: Brightness.dark,
    );
    expect(find.text('1 / 99').hitTestable(), findsOneWidget);
    await _check(tester);
    await tester.tap(find.byTooltip('テキスト検索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'PDF');
    await tester.pump();
    expect(find.byTooltip('次の一致').hitTestable(), findsOneWidget);
    await _check(tester);
  }, timeout: _timeout);

  testWidgets('form title and input sheet at 320dp and 200%', (tester) async {
    _setViewport(tester);
    const title = '文字を拡大して確認する長いファイル名のフォーム入力用資料.pdf';
    const name = '申請者の連絡先と日中の電話番号';
    await _show(
      tester,
      FormsPage<String>(
        title: title,
        initialPage: 0,
        pages: const [
          PageGeometry(
            cropBox: RectDto(x1: 0, y1: 0, x2: 400, y2: 400),
            rotation: 0,
          ),
        ],
        initialFields: [
          FormFieldDto(
            name: name,
            kind: 'text',
            textValue: '',
            checked: null,
            selected: const [],
            options: const [],
            readOnly: false,
            required_: true,
            multiline: false,
            password: false,
            comb: false,
            maxLen: null,
            multiSelect: false,
            edit: false,
            widgets: [
              FormWidgetDto(
                page: 0,
                rect: Float32List.fromList([45, 308, 140, 340]),
              ),
            ],
          ),
        ],
        preview: (_) => const ColoredBox(color: Colors.white),
        store: _UneditedFormStore(),
        canOverwrite: true,
        save: (_) async => 'saved',
      ),
    );
    final titleFinder = find.text(title);
    expect(tester.widget<Text>(titleFinder).maxLines, 1);
    expect(tester.widget<Text>(titleFinder).overflow, TextOverflow.ellipsis);
    expect(
      tester
          .getRect(find.byType(AppBar))
          .contains(tester.getCenter(titleFinder)),
      isTrue,
    );
    await tester.tap(find.bySemanticsLabel(RegExp('^$name、')));
    await tester.pumpAndSettle();

    // 200% では入力シートがスクロールし、入力欄へのフォーカスで項目名が
    // 画面外へ送られることがあるため、確認前に表示位置まで戻す。
    final label = find.text('$name（必須）');
    await tester.ensureVisible(label);
    await tester.pumpAndSettle();
    expect(label.hitTestable(), findsOneWidget);
    expect(tester.getSize(label).width, greaterThan(260));
    for (final button in ['前へ', '次へ', '完了']) {
      final finder = find.widgetWithText(TextButton, button);
      await tester.ensureVisible(finder);
      await tester.pumpAndSettle();
      expect(finder.hitTestable(), findsOneWidget);
      expect(
        tester.getTopLeft(finder).dy,
        greaterThanOrEqualTo(tester.getBottomLeft(label).dy),
      );
    }
    expect(tester.takeException(), isNull);
  }, timeout: _timeout);

  testWidgets('reorderable rows expose a working move-down action', (
    tester,
  ) async {
    final history = PageHistory(2);
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PageOrganizer(
          title: '資料.pdf',
          history: history,
          thumbnail: (_) => const SizedBox.shrink(),
          onSaveAs: (_) async {},
          onExtract: (_, _) async {},
        ),
      ),
    );
    await _moveDown(tester, find.byKey(const ValueKey('organizer-page-0')));
    expect(history.pages.map((page) => page.original), [1, 0]);

    final settings = InMemorySettingsStore();
    final items = HomeLayout.defaults.items;
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeCustomizePage(
          initial: HomeLayout.defaults,
          settings: settings,
        ),
      ),
    );
    await _moveDown(tester, find.byKey(ValueKey(items.first)));
    expect(
      (await settings.loadHomeLayout()).items.take(2),
      items.take(2).toList().reversed,
    );

    final images = [
      PickedImage('一枚目', Uint8List(1)),
      PickedImage('二枚目', Uint8List(1)),
    ];
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ImagePdfPage(
          images: images,
          create: (_, _, _, _, _) async => null,
        ),
      ),
    );
    await _moveDown(tester, find.text('一枚目'));
    expect(
      tester.getTopLeft(find.text('二枚目')).dy,
      lessThan(tester.getTopLeft(find.text('一枚目')).dy),
    );
  }, timeout: _timeout);

  testWidgets('page organizer selection at 320dp and 200%', (tester) async {
    _setViewport(tester);
    final history = PageHistory(3);
    await _show(
      tester,
      PageOrganizer(
        title: '資料.pdf',
        history: history,
        thumbnail: (_) => const SizedBox.shrink(),
        onSaveAs: (_) async {},
        onExtract: (_, _) async {},
      ),
    );
    final firstPageCheckbox = find.descendant(
      of: find.byKey(const ValueKey('organizer-page-0')),
      matching: find.byType(Checkbox),
    );
    await tester.ensureVisible(firstPageCheckbox);
    await tester.pumpAndSettle();
    await tester.tap(firstPageCheckbox.hitTestable());
    await tester.pumpAndSettle();
    expect(find.text('3 ページ · 1 選択'), findsOneWidget);
    await _check(tester);
  }, timeout: _timeout);

  testWidgets('history timeline and calendar at 320dp and 200%', (
    tester,
  ) async {
    _setViewport(tester);
    final services = _services();
    final now = services.clock();
    await services.history.recordOpen(
      docKey: 'file:///sample.pdf',
      displayName: '長いファイル名の履歴サンプル.pdf',
      nowMs: now.millisecondsSinceEpoch,
      utcOffsetMin: now.timeZoneOffset.inMinutes,
    );
    await _show(tester, HistoryPage(services: services, onOpen: (_) async {}));
    expect(find.text('長いファイル名の履歴サンプル.pdf').hitTestable(), findsOneWidget);
    await _check(tester);

    await tester.tap(find.text('カレンダー'));
    await tester.pumpAndSettle();
    final day = find.byKey(const ValueKey('calendar-day-9'));
    expect(tester.getSize(day).width, greaterThanOrEqualTo(48));
    expect(tester.getSize(day).height, greaterThanOrEqualTo(48));
    await tester.ensureVisible(day);
    await tester.pumpAndSettle();
    await tester.tap(day);
    await tester.pumpAndSettle();
    final semantics = find.bySemanticsLabel('12月9日、1件');
    expect(semantics, findsOneWidget);
    expect(
      tester.getSemantics(semantics).flagsCollection.isSelected,
      Tristate.isTrue,
    );
    await _check(tester);
  }, timeout: _timeout);

  testWidgets('library and selected entries at 320dp and 200%', (tester) async {
    _setViewport(tester);
    await _show(
      tester,
      LibraryPage(
        fileAccess: FakeFileAccess(),
        store: LibraryStore(_LibraryFs()),
      ),
    );
    final entry = find.text(_LibraryFs.name);
    expect(entry.hitTestable(), findsOneWidget);
    await _check(tester);
    await tester.longPress(entry);
    await tester.pumpAndSettle();
    expect(find.text('1 件を選択'), findsOneWidget);
    await _check(tester);
  }, timeout: _timeout);

  testWidgets('purchase and support actions at 320dp and 200%', (tester) async {
    _setViewport(tester);
    final controller = PurchaseController(
      gateway: _PurchaseGateway(),
      settings: InMemorySettingsStore(),
    );
    addTearDown(controller.dispose);
    await controller.initialize();
    await _show(tester, PurchasePage(controller: controller));
    expect(find.text('広告を削除（¥250）').hitTestable(), findsOneWidget);
    await _check(tester);
    await tester.scrollUntilVisible(find.text('応援（小）（¥250）'), 160);
    await tester.pumpAndSettle();
    await _check(tester);
  }, timeout: _timeout);

  testWidgets('customization screens at 320dp and 200%', (tester) async {
    _setViewport(tester);
    final settings = InMemorySettingsStore();
    await _show(
      tester,
      HomeCustomizePage(initial: HomeLayout.defaults, settings: settings),
    );
    expect(find.byType(SwitchListTile), findsOneWidget);
    await _check(tester);
    await _show(
      tester,
      ReaderToolbarCustomizePage(
        initial: ReaderToolbarLayout.defaults,
        onChanged: (_) {},
        settings: settings,
      ),
      brightness: Brightness.dark,
    );
    expect(find.byTooltip('初期状態に戻す'), findsOneWidget);
    await _check(tester);
  }, timeout: _timeout);
}

class _UneditedFormStore implements FormStore {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Reader extends ChangeNotifier implements ReaderActions {
  @override
  int get page => 1;

  @override
  int get pageCount => 99;

  @override
  bool hasMatches = false;

  @override
  String matchCount(AppLocalizations l10n) => hasMatches ? '1 / 2 件' : '0件';

  @override
  void search(String query) {
    hasMatches = query.isNotEmpty;
    notifyListeners();
  }

  @override
  Future<void> goToPage(int page) async {}

  @override
  Future<void> moveMatch({required bool forward}) async {}

  @override
  Future<List<ReaderOutlineEntry>> loadOutline() async => [];

  @override
  Widget thumbnail(int page) => const SizedBox.shrink();
}

class _LibraryFs implements LibraryFileSystem {
  static const name = '文字を拡大して確認する長いファイル名の資料.pdf';

  @override
  Future<void> initialize() async {}

  @override
  Future<FileSystemEntityType> type(String path) async =>
      path.isEmpty ? FileSystemEntityType.directory : FileSystemEntityType.file;

  @override
  Future<List<String>> children(String folder) async => [name];

  @override
  Future<DateTime> modified(String path) async => DateTime(2026, 12, 9);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _PurchaseGateway implements PurchaseGateway {
  @override
  bool get restoreListsAllOwned => false;

  @override
  Stream<StorePurchaseUpdate> get purchaseUpdates => const Stream.empty();

  @override
  Future<StoreProductQuery> queryProducts(Set<String> ids) async =>
      StoreProductQuery(
        available: true,
        products: {
          for (final id in ids)
            id: StoreProduct(id: id, title: id, price: '¥250'),
        },
      );

  @override
  Future<TipVerification> verifyTip(StorePurchaseUpdate purchase) async =>
      TipVerification.verified;

  @override
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() async =>
      AdRemovalEntitlement.unknown;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
