import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show LicenseRegistry;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/conversion/blank_pdf_dialog.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/workspace/workspace.dart';
import 'package:pdf_no_app/editor/page_history.dart';
import 'package:pdf_no_app/editor/page_organizer.dart';
import 'package:pdf_no_app/editor/pdf_processing_dialogs.dart';
import 'package:pdf_no_app/home/reader_toolbar_customize_page.dart';
import 'package:pdf_no_app/home/reader_toolbar_layout.dart';
import 'package:pdf_no_app/ui/pdf_password.dart';
import 'package:pdf_no_app/history/history_page.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/home_customize_page.dart';
import 'package:pdf_no_app/home/home_layout.dart';
import 'package:pdf_no_app/home/library_button.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/legal/licenses.dart';
import 'package:pdf_no_app/library/library_page.dart';
import 'package:pdf_no_app/library/library_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/ui/workspace_view.dart';

const _timeout = Timeout(Duration(seconds: 60));
const _narrowSize = Size(320, 480);

class _WorkspaceRouteObserver extends NavigatorObserver {
  Route<dynamic>? lastPushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    lastPushed = route;
  }
}

class _MemoryLibraryFs implements LibraryFileSystem {
  final entries = <String, FileSystemEntityType>{
    '': FileSystemEntityType.directory,
    '資料': FileSystemEntityType.directory,
    '資料/とても長い名前のサブフォルダ2026': FileSystemEntityType.directory,
    '資料/内側.pdf': FileSystemEntityType.file,
    '移動先': FileSystemEntityType.directory,
    '文書.pdf': FileSystemEntityType.file,
  };

  @override
  Future<void> initialize() async {}

  @override
  Future<FileSystemEntityType> type(String path) async =>
      entries[path] ?? FileSystemEntityType.notFound;

  @override
  Future<List<String>> children(String folder) async {
    final prefix = folder.isEmpty ? '' : '$folder/';
    return [
      for (final path in entries.keys)
        if (path.startsWith(prefix) &&
            path != folder &&
            !path.substring(prefix.length).contains('/'))
          path.substring(prefix.length),
    ];
  }

  @override
  Future<DateTime> modified(String path) async => DateTime(2026, 12, 9);

  @override
  Future<void> createFolder(String path) async {
    entries[path] = FileSystemEntityType.directory;
  }

  @override
  Future<void> delete(String path, {required bool folder}) async {
    entries.remove(path);
  }

  @override
  Future<void> rename(String from, String to, {required bool folder}) async {
    entries[to] = entries.remove(from)!;
    for (final child
        in entries.keys.where((path) => path.startsWith('$from/')).toList()) {
      entries['$to${child.substring(from.length)}'] = entries.remove(child)!;
    }
  }

  @override
  Future<void> copyPdf(String sourcePath, String to) async {
    entries[to] = FileSystemEntityType.file;
  }

  @override
  String localPath(String path) =>
      Platform.isWindows ? 'C:/library/$path' : '/library/$path';
}

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _wrapApp(
  Widget home, {
  double textScale = 1.3,
  Locale locale = const Locale('ja'),
  List<NavigatorObserver> observers = const [],
}) {
  return MaterialApp(
    locale: locale,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    navigatorObservers: observers,
    builder: (context, child) {
      return MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      );
    },
    home: home,
  );
}

Finder _iconButton(String tooltip) {
  return find.byWidgetPredicate(
    (widget) => widget is IconButton && widget.tooltip == tooltip,
  );
}

Future<void> _pumpFrames(WidgetTester tester) async {
  await tester.pump();
  expect(tester.takeException(), isNull);
  await tester.pump(const Duration(milliseconds: 300));
  expect(tester.takeException(), isNull);
  await tester.pump();
  expect(tester.takeException(), isNull);
}

Future<AppServices> _seededHistoryServices() async {
  final history = InMemoryHistoryRepository();
  Future<void> record(String key, String name, int day, int hour) {
    return history.recordOpen(
      docKey: key,
      displayName: name,
      utcOffsetMin: 540,
      nowMs: DateTime.utc(2026, 12, day, hour).millisecondsSinceEpoch,
    );
  }

  await record('a', 'Alpha.pdf', 8, 23);
  await record('b', 'Beta.pdf', 9, 12);
  await record('c', 'とても長いファイル名のテスト資料ドキュメント2026年12月版.pdf', 9, 13);
  await record('d', 'notes.pdf', 7, 10);
  await history.setFavorite(docKey: 'a', favorite: true);
  return AppServices(
    history: history,
    fileAccess: FakeFileAccess(),
    settings: InMemorySettingsStore(),
    clock: () => DateTime(2026, 12, 9),
  );
}

void main() {
  for (final locale in const [Locale('en'), Locale('ja')]) {
    final ja = locale.languageCode == 'ja';
    for (final scale in [1.0, 1.3]) {
      testWidgets('localized home at 360dp ($locale, scale $scale)', (
        tester,
      ) async {
        _setViewport(tester, const Size(360, 640));
        final display = ValueNotifier(const DisplaySettings());
        addTearDown(display.dispose);
        await tester.pumpWidget(
          _wrapApp(
            HomePage(
              services: await _seededHistoryServices(),
              display: display,
              onDisplayChanged: (_) async {},
            ),
            locale: locale,
            textScale: scale,
          ),
        );
        await _pumpFrames(tester);
        expect(find.text(ja ? 'PDFのアプリ' : 'PDF no App'), findsOneWidget);
        expect(
          find.text(ja ? 'PDFを開く（複数選択可）' : 'Open PDFs (multiple selection)'),
          findsOneWidget,
        );
      });
    }

    testWidgets(
      'localized workspace and display settings fit at 360dp ($locale)',
      (tester) async {
        _setViewport(tester, const Size(360, 640));
        final services = await _seededHistoryServices();
        final access = services.fileAccess as FakeFileAccess;
        final document = Uri.file(
          Platform.isWindows ? 'C:/test/sample.pdf' : '/test/sample.pdf',
        );
        access.files[document.toFilePath()] = Uint8List(0);
        final ids = counterIdGen();
        final documents = WorkspaceDocuments(services);
        final workspace = await documents.open(
          Workspace.empty(ids),
          PickedDocument(
            documentKey: document.toString(),
            displayName: 'sample.pdf',
          ),
          ids,
          restore: false,
        );
        final display = ValueNotifier(const DisplaySettings());
        addTearDown(display.dispose);
        await tester.pumpWidget(
          _wrapApp(
            WorkspacePage(
              initial: workspace,
              ids: ids,
              documents: documents,
              display: display,
              onChanged: (_) {},
              onDisplayChanged: (_) async {},
              readPdfDirection: ({required path}) async => null,
              openPdf: (_, _) async => throw const FormatException('Test PDF'),
            ),
            locale: locale,
            textScale: 1,
          ),
        );
        await _pumpFrames(tester);
        expect(find.text('sample.pdf'), findsOneWidget);
        await tester.tap(
          find.byTooltip(
            ja ? 'ワークスペースの表示と操作' : 'Workspace display and actions',
          ),
        );
        await _pumpFrames(tester);
        final settings = find.text(ja ? '表示設定' : 'Display settings');
        await tester.ensureVisible(settings);
        await tester.tap(settings);
        await _pumpFrames(tester);
        expect(
          find.text(ja ? 'ページ色を反転' : 'Invert page colors'),
          findsOneWidget,
        );
      },
    );

    testWidgets('localized screens fit at 360dp ($locale)', (tester) async {
      _setViewport(tester, const Size(360, 640));
      final services = await _seededHistoryServices();
      final screens = <(Widget, String)>[
        (
          HistoryPage(services: services, initialTab: 1, onOpen: (_) async {}),
          ja ? '2026年12月' : 'December 2026',
        ),
        (
          PageOrganizer(
            title: 'sample.pdf',
            history: PageHistory(3),
            thumbnail: (_) => const SizedBox.shrink(),
            onSaveAs: (_) async {},
            onExtract: (_, _) async {},
            onSplit: (_, _) async {},
          ),
          ja ? 'ページを整理' : 'Organize pages',
        ),
        (
          HomeCustomizePage(
            initial: HomeLayout.defaults,
            settings: services.settings,
          ),
          ja ? 'ホームをカスタマイズ' : 'Customize home',
        ),
        (
          ReaderToolbarCustomizePage(
            initial: ReaderToolbarLayout.defaults,
            settings: services.settings,
            onChanged: (_) {},
          ),
          ja ? 'ツールバーをカスタマイズ' : 'Customize toolbar',
        ),
      ];
      for (final (screen, title) in screens) {
        await tester.pumpWidget(_wrapApp(screen, locale: locale, textScale: 1));
        await _pumpFrames(tester);
        expect(find.text(title), findsOneWidget);
        if (screen is HistoryPage) {
          expect(find.text(ja ? '月' : 'Mon'), findsOneWidget);
        }
      }
    });

    testWidgets('localized dialogs fit at 360dp ($locale)', (tester) async {
      _setViewport(tester, const Size(360, 640));
      late BuildContext dialogContext;
      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) {
              dialogContext = context;
              return const Scaffold();
            },
          ),
          locale: locale,
          textScale: 1,
        ),
      );

      final password = showPdfPasswordDialog(dialogContext, incorrect: false);
      await _pumpFrames(tester);
      expect(
        find.text(ja ? 'PDFのパスワードを入力' : 'Enter the PDF password'),
        findsOneWidget,
      );
      await tester.tap(find.text(ja ? 'キャンセル' : 'Cancel'));
      await _pumpFrames(tester);
      expect(await password, isNull);

      final blank = chooseAndCreateBlankPdf(dialogContext);
      await _pumpFrames(tester);
      expect(
        find.text(ja ? '白紙の PDF を作成' : 'Create blank PDF'),
        findsOneWidget,
      );
      await tester.tap(find.text(ja ? 'キャンセル' : 'Cancel'));
      await _pumpFrames(tester);
      expect(await blank, isNull);

      final imposition = askImposition(dialogContext, 6);
      await _pumpFrames(tester);
      expect(
        find.text(
          ja ? 'ページ集約・冊子・余白調整' : 'Multiple pages, booklet, and margins',
        ),
        findsOneWidget,
      );
      expect(
        find.text(ja ? '処理後のページ数 3 ページ' : 'Output: 3 pages'),
        findsOneWidget,
      );
      await tester.tap(find.text(ja ? 'キャンセル' : 'Cancel'));
      await _pumpFrames(tester);
      expect(await imposition, isNull);
    });
  }
  setUpAll(() {
    LicenseRegistry.addLicense(() async* {
      final bundle =
          'narrow_test_pkg 1.0\nLicense: Apache-2.0\n\nSample license text.\n'
          '\n${'=' * 24}\n'
          'another_pkg 2.0\nLicense: MIT\n\nMIT license body.\n';
      for (final entry in splitLicenseBundle(bundle)) {
        yield entry;
      }
    });
  });

  testWidgets(
    'HistoryPage timeline, search, filter, and calendar work at 320x480 with textScaler 1.3',
    (tester) async {
      _setViewport(tester, _narrowSize);
      final services = await _seededHistoryServices();

      await tester.pumpWidget(
        _wrapApp(HistoryPage(services: services, onOpen: (_) async {})),
      );
      await _pumpFrames(tester);

      expect(find.text('2026年12月9日'), findsOneWidget);

      await tester.tap(_iconButton('お気に入りに追加').first);
      await _pumpFrames(tester);

      await tester.tap(find.text('お気に入りのみ'));
      await _pumpFrames(tester);
      await tester.tap(find.text('お気に入りのみ'));
      await _pumpFrames(tester);

      await tester.tap(_iconButton('検索'));
      await _pumpFrames(tester);
      await tester.enterText(find.byType(TextField), 'Alpha');
      await _pumpFrames(tester);
      expect(find.text('Alpha.pdf'), findsOneWidget);
      await tester.tap(_iconButton('検索を閉じる'));
      await _pumpFrames(tester);

      await tester.tap(find.text('カレンダー'));
      await _pumpFrames(tester);

      final day9 = find.byKey(const ValueKey('calendar-day-9'));
      expect(
        find.descendant(of: day9, matching: find.widgetWithText(Badge, '3')),
        findsOneWidget,
      );
      await tester.ensureVisible(day9);
      await _pumpFrames(tester);
      await tester.tap(day9.hitTestable());
      await _pumpFrames(tester);

      final calendarScroll = find.descendant(
        of: find.byKey(const PageStorageKey('history-calendar')),
        matching: find.byWidgetPredicate(
          (widget) =>
              widget is Scrollable &&
              widget.axisDirection == AxisDirection.down,
        ),
      );
      final dayHistory = find.text('12月9日の履歴');
      await tester.scrollUntilVisible(
        dayHistory,
        120,
        scrollable: calendarScroll,
      );
      await _pumpFrames(tester);
      expect(dayHistory.hitTestable(), findsOneWidget);

      final previousMonth = find.byTooltip('前の月');
      await tester.scrollUntilVisible(
        previousMonth,
        -120,
        scrollable: calendarScroll,
      );
      await _pumpFrames(tester);

      await tester.tap(previousMonth.hitTestable());
      await _pumpFrames(tester);
      expect(find.text('2026年11月'), findsOneWidget);
      final nextMonth = find.byTooltip('次の月');
      await tester.ensureVisible(nextMonth);
      await _pumpFrames(tester);
      await tester.tap(nextMonth.hitTestable());
      await _pumpFrames(tester);
      expect(find.text('2026年12月'), findsOneWidget);
    },
    timeout: _timeout,
  );

  testWidgets(
    'HistoryPage dialogs and delete sheet work at 320x480 with textScaler 1.3',
    (tester) async {
      _setViewport(tester, _narrowSize);
      final services = await _seededHistoryServices();

      await tester.pumpWidget(
        _wrapApp(HistoryPage(services: services, onOpen: (_) async {})),
      );
      await _pumpFrames(tester);

      await tester.longPress(find.text('Beta.pdf'));
      await _pumpFrames(tester);
      expect(find.text('この履歴を削除'), findsOneWidget);
      expect(find.text('このファイルの履歴をすべて削除'), findsOneWidget);
      await tester.tap(find.text('この履歴を削除'));
      await _pumpFrames(tester);

      await tester.tap(find.byTooltip('履歴の設定'));
      await _pumpFrames(tester);
      await tester.tap(find.text('履歴の記録'));
      await _pumpFrames(tester);
      await tester.tap(find.text('閲覧履歴を記録する'));
      await _pumpFrames(tester);
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await _pumpFrames(tester);

      await tester.tap(find.byTooltip('履歴の設定'));
      await _pumpFrames(tester);
      await tester.tap(find.text('保存期間'));
      await _pumpFrames(tester);
      await tester.ensureVisible(find.text('30日'));
      await tester.tap(find.text('30日'));
      await _pumpFrames(tester);

      await tester.tap(find.byTooltip('履歴の設定'));
      await _pumpFrames(tester);
      await tester.tap(find.text('すべて削除'));
      await _pumpFrames(tester);
      await tester.ensureVisible(find.text('キャンセル'));
      await tester.tap(find.text('キャンセル'));
      await _pumpFrames(tester);
    },
    timeout: _timeout,
  );

  testWidgets(
    'LibraryPage and folder dialogs work at 320x480 with textScaler 1.3',
    (tester) async {
      _setViewport(tester, _narrowSize);
      final fs = _MemoryLibraryFs();

      await tester.pumpWidget(
        _wrapApp(
          LibraryPage(fileAccess: FakeFileAccess(), store: LibraryStore(fs)),
        ),
      );
      await _pumpFrames(tester);

      await tester.tap(find.byTooltip('文書.pdfの操作'));
      await _pumpFrames(tester);
      await tester.tap(find.text('名前を変更'));
      await _pumpFrames(tester);
      await tester.enterText(find.byType(TextField), 'a/b');
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await _pumpFrames(tester);
      expect(find.text('使用できない名前です。'), findsOneWidget);
      await tester.ensureVisible(find.text('キャンセル'));
      await tester.tap(find.text('キャンセル'));
      await _pumpFrames(tester);

      await tester.tap(find.byTooltip('文書.pdfの操作'));
      await _pumpFrames(tester);
      await tester.tap(find.text('移動'));
      await _pumpFrames(tester);
      expect(find.text('移動先を選択'), findsOneWidget);
      await tester.tap(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('移動先'),
        ),
      );
      await _pumpFrames(tester);
      await tester.ensureVisible(find.text('ここに移動'));
      await tester.tap(find.text('ここに移動'));
      await _pumpFrames(tester);
      expect(fs.entries, contains('移動先/文書.pdf'));

      await tester.tap(find.byTooltip('フォルダを作成'));
      await _pumpFrames(tester);
      await tester.enterText(find.byType(TextField), '新規フォルダ');
      await tester.ensureVisible(find.text('保存'));
      await tester.tap(find.text('保存'));
      await _pumpFrames(tester);
      expect(find.text('新規フォルダ'), findsOneWidget);

      await tester.tap(find.text('資料'));
      await _pumpFrames(tester);
      await tester.tap(find.text('とても長い名前のサブフォルダ2026'));
      await _pumpFrames(tester);
      expect(find.text('このフォルダは空です'), findsOneWidget);
      final rootBreadcrumb = find.widgetWithText(TextButton, 'ライブラリ');
      await tester.ensureVisible(rootBreadcrumb);
      await tester.tap(rootBreadcrumb);
      await _pumpFrames(tester);

      await tester.longPress(find.text('移動先'));
      await _pumpFrames(tester);
      expect(find.text('1 件を選択'), findsOneWidget);
      await tester.tap(_iconButton('選択した項目を削除'));
      await _pumpFrames(tester);
      await tester.ensureVisible(find.text('キャンセル'));
      await tester.tap(find.text('キャンセル'));
      await _pumpFrames(tester);
      await tester.tap(_iconButton('選択を解除'));
      await _pumpFrames(tester);
    },
    timeout: _timeout,
  );

  testWidgets('Home opens the library at 320x480 with textScaler 1.3', (
    tester,
  ) async {
    _setViewport(tester, _narrowSize);
    final settings = InMemorySettingsStore();
    final libraryStore = LibraryStore(_MemoryLibraryFs());
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);

    await tester.pumpWidget(
      _wrapApp(
        HomePage(
          services: AppServices(
            history: InMemoryHistoryRepository(),
            settings: settings,
            fileAccess: FakeFileAccess(),
            libraryStore: libraryStore,
          ),
          display: display,
          onDisplayChanged: (_) async {},
        ),
      ),
    );
    await _pumpFrames(tester);

    expect(find.byType(HomeLibraryButton), findsOneWidget);
    await tester.tap(find.byTooltip('ホームをカスタマイズ'));
    await _pumpFrames(tester);

    await tester.tap(find.text('起動時に前回のワークスペースを開く'));
    await _pumpFrames(tester);
    expect(await settings.loadAutoRestoreWorkspace(), isTrue);

    await tester.tap(_iconButton('最近のファイルを削除'));
    await _pumpFrames(tester);
    expect((await settings.loadHomeLayout()).items, [
      HomeItemType.openFiles,
      HomeItemType.folders,
    ]);

    await tester.ensureVisible(find.text('最近のファイル'));
    await tester.tap(find.text('最近のファイル'));
    await _pumpFrames(tester);
    expect((await settings.loadHomeLayout()).items, HomeLayout.defaults.items);

    await tester.tap(find.byType(BackButton));
    await _pumpFrames(tester);

    await tester.tap(find.byType(HomeLibraryButton));
    await _pumpFrames(tester);
    expect(find.byType(LibraryPage), findsOneWidget);
  }, timeout: _timeout);

  testWidgets('library selection opens a workspace tab and records history', (
    tester,
  ) async {
    final fs = _MemoryLibraryFs();
    const name = '文書.pdf';
    final uri = Uri.file(fs.localPath(name));
    final path = uri.toFilePath();
    final files = FakeFileAccess()..files[path] = Uint8List(0);
    final history = InMemoryHistoryRepository();
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);
    final observer = _WorkspaceRouteObserver();
    await tester.pumpWidget(
      _wrapApp(
        HomePage(
          services: AppServices(
            history: history,
            settings: InMemorySettingsStore(),
            fileAccess: files,
            libraryStore: LibraryStore(fs),
          ),
          display: display,
          onDisplayChanged: (_) async {},
        ),
        observers: [observer],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(HomeLibraryButton));
    await tester.pumpAndSettle();
    expect(find.byType(LibraryPage), findsOneWidget);
    await tester.tap(find.text(name));
    await tester.idle();

    // Inspect the pushed workspace before rendering starts the native PDF engine.
    final route = observer.lastPushed as MaterialPageRoute<void>;
    final workspace = route.builder(
      tester.element(find.byType(HomePage, skipOffstage: false)),
    ) as WorkspacePage;
    expect(workspace.initial.allViews.single.documentKey, uri.toString());
    expect(files.openHandles.values, [path]);
    expect((await history.recentDocuments(limit: 8)).single.displayName, name);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('home app bar actions fit a 320dp phone (#152)', (tester) async {
    _setViewport(tester, _narrowSize);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);
    await tester.pumpWidget(
      _wrapApp(
        HomePage(
          services: AppServices(
            history: InMemoryHistoryRepository(),
            settings: InMemorySettingsStore(),
            fileAccess: FakeFileAccess(),
          ),
          display: display,
          onDisplayChanged: (_) async {},
        ),
      ),
    );
    await _pumpFrames(tester);

    final bar = tester.getRect(find.byType(AppBar));
    final actions = find.descendant(
      of: find.byType(AppBar),
      matching: find.byWidgetPredicate(
        (widget) => widget is IconButton || widget is PopupMenuButton,
      ),
    );
    expect(actions, findsWidgets);
    for (final element in actions.evaluate()) {
      final rect = tester.getRect(find.byWidget(element.widget));
      expect(rect.right, lessThanOrEqualTo(bar.right));
      expect(rect.left, greaterThanOrEqualTo(bar.left));
    }
    expect(tester.takeException(), isNull);

    await tester.tap(find.byTooltip('その他'));
    await _pumpFrames(tester);
    expect(find.text('広告を削除・応援'), findsOneWidget);
    expect(find.text('ライセンス'), findsOneWidget);
  });

  testWidgets(
    'LicensePage renders and navigates back at 320x480 with textScaler 1.3',
    (tester) async {
      _setViewport(tester, _narrowSize);

      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: OutlinedButton(
                  onPressed: () {
                    showLicensePage(
                      context: context,
                      applicationName: 'PDFのアプリ',
                      applicationLegalese:
                          'Apache License 2.0\n「PDFのアプリ」の名称・ロゴ・アイコンは商標方針に従います。',
                    );
                  },
                  child: const Text('ライセンスを開く'),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester);

      await tester.tap(find.text('ライセンスを開く'));
      await _pumpFrames(tester);
      await _pumpFrames(tester);

      expect(find.text('PDFのアプリ'), findsWidgets);
      expect(find.text('another_pkg 2.0'), findsOneWidget);

      await tester.tap(find.byType(BackButton));
      await _pumpFrames(tester);
      expect(find.text('ライセンスを開く'), findsOneWidget);
    },
    timeout: _timeout,
  );

  testWidgets(
    'target screens render without errors across 320x480, 375x667, and 1366x1024',
    (tester) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1.0;

      for (final size in const [
        Size(320, 480),
        Size(375, 667),
        Size(1366, 1024),
      ]) {
        tester.view.physicalSize = size;
        final services = await _seededHistoryServices();

        await tester.pumpWidget(
          _wrapApp(
            HistoryPage(
              services: services,
              initialTab: 1,
              onOpen: (_) async {},
            ),
          ),
        );
        await _pumpFrames(tester);

        await tester.pumpWidget(
          _wrapApp(
            LibraryPage(
              fileAccess: FakeFileAccess(),
              store: LibraryStore(_MemoryLibraryFs()),
            ),
          ),
        );
        await _pumpFrames(tester);

        await tester.pumpWidget(
          _wrapApp(
            HomeCustomizePage(
              initial: HomeLayout.defaults,
              settings: InMemorySettingsStore(),
            ),
          ),
        );
        await _pumpFrames(tester);
      }
    },
    timeout: _timeout,
  );
}
