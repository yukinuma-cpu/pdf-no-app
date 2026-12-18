import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/ui/pdf_password.dart';
import 'package:pdf_no_app/ui/workspace_view.dart';
import 'package:pdf_no_app/workspace/workspace.dart';
import 'package:pdfrx/pdfrx.dart';

const _systemUi = MethodChannel('jp.pdfnoapp.app/reader_system_ui');

// A single synthetic page, keeping the real PdfViewer and its controller in
// the widget tree without starting a native PDFium worker in a widget test.
class _SwipeDocument extends Fake implements PdfDocument {
  @override
  String get sourceName => 'test:edge-third';
  @override
  bool get isEncrypted => false;
  @override
  PdfPermissions? get permissions => null;
  @override
  Stream<PdfDocumentEvent> get events => const Stream.empty();
  @override
  late final List<PdfPage> pages = [_SwipePage(this)];
  @override
  Future<void> dispose() async {}
  @override
  Future<void> loadPagesProgressively<T>({
    PdfPageLoadingCallback<T>? onPageLoadProgress,
    T? data,
    Duration loadUnitDuration = const Duration(milliseconds: 250),
    int? startPageNumber,
  }) async {}
  @override
  bool isIdenticalDocumentHandle(Object? other) => identical(this, other);
}

class _SwipePage extends Fake implements PdfPage {
  _SwipePage(this.document);

  @override
  final PdfDocument document;
  @override
  int get pageNumber => 1;
  @override
  double get width => 600;
  @override
  double get height => 800;
  @override
  bool get isLoaded => true;
  @override
  PdfPageRotation get rotation => PdfPageRotation.none;
  @override
  Future<PdfPageRawText?> loadText() async => null;
  @override
  Future<List<PdfLink>> loadLinks({
    bool compact = false,
    bool enableAutoLinkDetection = true,
  }) async => const [];
  @override
  PdfPageRenderCancellationToken createCancellationToken() => _SwipeToken();
  @override
  Future<PdfImage?> render({
    int x = 0,
    int y = 0,
    int? width,
    int? height,
    double? fullWidth,
    double? fullHeight,
    int? backgroundColor,
    PdfPageRotation? rotationOverride,
    PdfAnnotationRenderingMode annotationRenderingMode =
        PdfAnnotationRenderingMode.annotationAndForms,
    int flags = PdfPageRenderFlags.none,
    PdfPageRenderCancellationToken? cancellationToken,
    PdfPageRenderPriority? priority,
  }) async => PdfImage.createFromBgraData(
    Uint8List.fromList([255, 255, 255, 255]),
    width: 1,
    height: 1,
  );
}

class _SwipeToken implements PdfPageRenderCancellationToken {
  @override
  bool isCanceled = false;
  @override
  void cancel() => isCanceled = true;
}

Future<(Workspace, WorkspaceDocuments, IdGen)> _workspace(
  List<String> names,
) async {
  final access = FakeFileAccess();
  final documents = WorkspaceDocuments(
    AppServices(
      history: InMemoryHistoryRepository(),
      settings: InMemorySettingsStore(),
      fileAccess: access,
    ),
  );
  final ids = counterIdGen();
  var workspace = Workspace.empty(ids);
  for (final name in names) {
    final uri = Uri.file(Platform.isWindows ? 'C:/test/$name' : '/test/$name');
    access.files[uri.toFilePath()] = Uint8List(0);
    workspace = await documents.open(
      workspace,
      PickedDocument(documentKey: uri.toString(), displayName: name),
      ids,
      restore: false,
    );
  }
  return (workspace, documents, ids);
}

Future<void> _show(
  WidgetTester tester,
  (Workspace, WorkspaceDocuments, IdGen) setup, {
  OpenViewerPdf? openPdf,
}) async {
  final display = ValueNotifier(const DisplaySettings());
  addTearDown(display.dispose);
  await tester.pumpWidget(
    MaterialApp(
      locale: const Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: WorkspacePage(
        initial: setup.$1,
        ids: setup.$3,
        documents: setup.$2,
        display: display,
        onChanged: (_) {},
        onDisplayChanged: (_) async {},
        readPdfDirection: ({required path}) async => null,
        // Keep the workspace chrome without starting PDFium.
        openPdf:
            openPdf ?? (_, _) async => throw const FormatException('test PDF'),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

/// The content area below the one-row top bar.
Rect _content(WidgetTester tester) {
  final scaffold = tester.getRect(find.byType(Scaffold));
  final menu = tester.getRect(find.byTooltip('ワークスペースの表示と操作'));
  return Rect.fromLTRB(
    scaffold.left,
    menu.bottom,
    scaffold.right,
    scaffold.bottom,
  );
}

void main() {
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

  testWidgets('swiping right from the left third opens the tab list', (
    tester,
  ) async {
    await _show(tester, await _workspace(['a.pdf', 'b.pdf']));
    final content = _content(tester);
    final tabs = find.byKey(const Key('workspace-tabs'));

    // A drag that starts in the middle third stays with the document.
    await tester.dragFrom(content.center, const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);
    final start = Offset(content.left + content.width / 4, content.center.dy);
    for (final delta in [
      const Offset(0, 120),
      const Offset(120, 100),
      const Offset(40, 0),
      const Offset(-120, 0),
    ]) {
      await tester.dragFrom(start, delta);
      await tester.pumpAndSettle();
      expect(tabs, findsNothing);
    }

    final held = await tester.startGesture(start);
    await tester.pump(const Duration(milliseconds: 600));
    await held.moveBy(
      const Offset(100, 0),
      timeStamp: const Duration(milliseconds: 600),
    );
    await held.up(timeStamp: const Duration(milliseconds: 600));
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);

    final first = await tester.startGesture(start);
    final second = await tester.startGesture(start + const Offset(40, 60));
    await first.moveBy(const Offset(100, 0));
    await second.up();
    await first.up();
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);

    await tester.dragFrom(
      Offset(start.dx, content.top + 12),
      const Offset(48, 0),
    );
    await tester.pumpAndSettle();
    expect(tabs, findsOneWidget);
    expect(find.descendant(of: tabs, matching: find.text('a.pdf')), findsOne);
    expect(find.descendant(of: tabs, matching: find.text('b.pdf')), findsOne);

    // A tap outside the menu closes it.
    await tester.tapAt(Offset(content.right - 8, content.center.dy));
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);

    // The first drag in the page slid the top bar away; a tap restores it.
    expect(find.byTooltip('開いているタブ（2）').hitTestable(), findsNothing);
    await tester.tapAt(content.center);
    await tester.pumpAndSettle();
    expect(find.byTooltip('開いているタブ（2）').hitTestable(), findsOneWidget);

    // The button opens it too; a swipe back towards the edge closes it.
    await tester.tap(find.byTooltip('開いているタブ（2）'));
    await tester.pumpAndSettle();
    expect(tabs, findsOneWidget);
    await tester.drag(tabs, const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);
  });

  testWidgets('tab list switches and closes tabs', (tester) async {
    await _show(tester, await _workspace(['a.pdf', 'b.pdf']));
    final tabs = find.byKey(const Key('workspace-tabs'));
    expect(find.byTooltip('開いているタブ（2）'), findsOneWidget);
    expect(find.text('b.pdf'), findsOneWidget); // the open document's name

    await tester.tap(find.byTooltip('開いているタブ（2）'));
    await tester.pumpAndSettle();
    await tester.tap(find.descendant(of: tabs, matching: find.text('a.pdf')));
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);
    expect(find.text('a.pdf'), findsOneWidget);

    await tester.tap(find.byTooltip('開いているタブ（2）'));
    await tester.pumpAndSettle();
    final bTile = find.ancestor(
      of: find.descendant(of: tabs, matching: find.text('b.pdf')),
      matching: find.byType(ListTile),
    );
    await tester.tap(
      find.descendant(of: bTile, matching: find.byTooltip('タブを閉じる')),
    );
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: tabs, matching: find.text('b.pdf')),
      findsNothing,
    );
    expect(find.byTooltip('開いているタブ（1）'), findsOneWidget);
    expect(find.byTooltip('PDFを開く（複数選択可）'), findsOneWidget);
  });

  testWidgets('floating windows take priority over the left third', (
    tester,
  ) async {
    final setup = await _workspace(['a.pdf']);
    final floating = setup.$1.addFloating(
      null,
      setup.$3,
      x: 30,
      y: 30,
      width: 300,
      height: 300,
    );
    await _show(tester, (floating, setup.$2, setup.$3));
    final window = tester.getRect(
      find.byKey(ValueKey(floating.floats.single.group.id)),
    );
    final tabs = find.byKey(const Key('workspace-tabs'));
    await tester.dragFrom(
      Offset(window.left + 100, window.center.dy),
      const Offset(120, 0),
    );
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);

    await tester.dragFrom(
      Offset(window.left + 100, window.bottom + 40),
      const Offset(120, 0),
    );
    await tester.pumpAndSettle();
    expect(tabs, findsOneWidget);
  });

  testWidgets('split windows list their tabs separately and can move tabs', (
    tester,
  ) async {
    final setup = await _workspace(['a.pdf', 'b.pdf']);
    final split = setup.$1.splitFocused(SplitAxis.horizontal, setup.$3);
    await _show(tester, (split, setup.$2, setup.$3));
    final tabs = find.byKey(const Key('workspace-tabs'));
    await tester.tap(find.byTooltip(RegExp('^開いているタブ')).first);
    await tester.pumpAndSettle();
    expect(
      find.descendant(of: tabs, matching: find.textContaining('ウィンドウ 1')),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tabs, matching: find.textContaining('ウィンドウ 2')),
      findsOneWidget,
    );
    expect(find.byTooltip('ウィンドウ 1 でPDFを開く'), findsOneWidget);
    expect(find.byTooltip('ウィンドウ 2 でPDFを開く'), findsOneWidget);

    final aTile = find.ancestor(
      of: find.descendant(of: tabs, matching: find.text('a.pdf')),
      matching: find.byType(ListTile),
    );
    final before = tester.getTopLeft(aTile.first).dy;
    await tester.tap(
      find.descendant(of: aTile.first, matching: find.byTooltip('別のウィンドウへ移動')),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('へ移動').last);
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(aTile.first).dy, isNot(before));
  });

  testWidgets('Android keeps the system back gesture at the edge', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    tester.view.systemGestureInsets = const FakeViewPadding(
      left: 32,
      right: 32,
    );
    addTearDown(tester.view.resetSystemGestureInsets);
    final calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_systemUi, (call) async {
          calls.add(call);
          return null;
        });
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(_systemUi, null),
    );
    await _show(tester, await _workspace(['a.pdf']));
    final exclusion = calls.where((c) => c.method == 'setGestureExclusion');
    expect(exclusion, isNotEmpty);
    expect(exclusion.single.arguments, isEmpty);
    final content = _content(tester);
    final inset = 32 / tester.view.devicePixelRatio;
    final tabs = find.byKey(const Key('workspace-tabs'));
    await tester.dragFrom(
      Offset(content.left + inset / 2, content.center.dy),
      const Offset(120, 0),
    );
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);
    await tester.dragFrom(
      Offset(content.left + content.width / 4, content.center.dy),
      const Offset(120, 0),
    );
    await tester.pumpAndSettle();
    expect(tabs, findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(exclusion, hasLength(1));
  });

  test('inward swipes give a zoomed document priority until its edge', () {
    const document = Size(600, 800);
    const middle = Rect.fromLTWH(150, 0, 300, 400);
    expect(readerCanPanInward(middle, document, 2, fromLeft: true), isTrue);
    expect(readerCanPanInward(middle, document, 2, fromLeft: false), isTrue);
    const left = Rect.fromLTWH(0, 0, 300, 400);
    expect(readerCanPanInward(left, document, 2, fromLeft: true), isFalse);
    expect(readerCanPanInward(left, document, 2, fromLeft: false), isTrue);
    const right = Rect.fromLTWH(300, 0, 300, 400);
    expect(readerCanPanInward(right, document, 2, fromLeft: true), isTrue);
    expect(readerCanPanInward(right, document, 2, fromLeft: false), isFalse);
    const fitted = Rect.fromLTWH(0, 0, 600, 800);
    expect(readerCanPanInward(fitted, document, 1, fromLeft: true), isFalse);
    expect(readerCanPanInward(fitted, document, 1, fromLeft: false), isFalse);
    // At fit width the page fills the view and only the layout margins (8)
    // lie outside it: that is not room to pan.
    const withMargins = Size(616, 800);
    const page = Rect.fromLTWH(8, 0, 600, 780);
    expect(readerCanPanInward(page, withMargins, 1, fromLeft: true), isFalse);
    expect(readerCanPanInward(page, withMargins, 1, fromLeft: false), isFalse);
  });

  testWidgets('iOS reserves the first 20 logical pixels for Back', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _show(tester, await _workspace(['a.pdf']));
    final content = _content(tester);
    final tabs = find.byKey(const Key('workspace-tabs'));
    await tester.dragFrom(
      Offset(content.left + 10, content.center.dy),
      const Offset(120, 0),
    );
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);
    await tester.dragFrom(
      Offset(content.left + 24, content.center.dy),
      const Offset(120, 0),
    );
    await tester.pumpAndSettle();
    expect(tabs, findsOneWidget);
  });

  testWidgets('zoomed reader pans before either side menu can open', (
    tester,
  ) async {
    tester.view.systemGestureInsets = const FakeViewPadding(right: 60);
    addTearDown(tester.view.resetSystemGestureInsets);
    await _show(
      tester,
      await _workspace(['zoom.pdf']),
      openPdf: (_, _) async => _SwipeDocument(),
    );
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    final viewer = find.byType(PdfViewer);
    final controller = tester.widget<PdfViewer>(viewer).controller!;
    expect(controller.isReady, isTrue);
    await controller.setZoom(
      controller.centerPosition,
      3,
      duration: Duration.zero,
    );
    await tester.pumpAndSettle();
    final area = tester.getRect(viewer);
    final left = Offset(area.left + area.width / 4, area.center.dy);
    final right = Offset(area.right - area.width / 4, area.center.dy);
    final tabs = find.byKey(const Key('workspace-tabs'));
    final thumbnails = find.byKey(const Key('reader-thumbnails'));
    expect(
      readerCanPanInward(
        controller.visibleRect,
        controller.documentSize,
        controller.currentZoom,
        fromLeft: true,
      ),
      isTrue,
    );
    await tester.dragFrom(left, const Offset(80, 0));
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);
    expect(
      readerCanPanInward(
        controller.visibleRect,
        controller.documentSize,
        controller.currentZoom,
        fromLeft: false,
      ),
      isTrue,
    );
    await tester.dragFrom(right, const Offset(-80, 0));
    await tester.pumpAndSettle();
    expect(thumbnails, findsNothing);

    // Fit the document horizontally, leaving no room to pan.
    await controller.setZoom(
      controller.centerPosition,
      controller.viewSize.width / controller.documentSize.width,
      duration: Duration.zero,
    );
    await tester.pumpAndSettle();
    await tester.dragFrom(
      Offset(
        area.right - 60 / tester.view.devicePixelRatio / 2,
        area.center.dy,
      ),
      const Offset(-120, 0),
    );
    await tester.pumpAndSettle();
    expect(thumbnails, findsNothing);
    await tester.dragFrom(right, const Offset(-120, 0));
    await tester.pumpAndSettle();
    expect(thumbnails, findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(seconds: 1));
    // pdfrx's controller never becomes ready in widget tests; the pan check
    // (readerCanPanInward) is unit-tested above and zoomed swipes are checked
    // on a phone.
  }, skip: true);

  testWidgets('the tab list opens scrolled to the shown tab', (tester) async {
    final names = [for (var i = 1; i <= 30; i++) 'doc$i.pdf'];
    await _show(tester, await _workspace(names));
    await tester.tap(find.byTooltip('開いているタブ（30）'));
    await tester.pumpAndSettle();
    final tabs = find.byKey(const Key('workspace-tabs'));
    // The last opened document is shown; its row is in view, the first is not.
    expect(
      find.descendant(of: tabs, matching: find.text('doc30.pdf')).hitTestable(),
      findsOneWidget,
    );
    expect(
      find.descendant(of: tabs, matching: find.text('doc1.pdf')).hitTestable(),
      findsNothing,
    );
  });
}
