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
import 'package:pdf_no_app/ui/workspace_view.dart';
import 'package:pdf_no_app/workspace/workspace.dart';

const _systemUi = MethodChannel('jp.pdfnoapp.app/reader_system_ui');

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
  (Workspace, WorkspaceDocuments, IdGen) setup,
) async {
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
        openPdf: (_, _) async => throw const FormatException('test PDF'),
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

  testWidgets('swiping right from the left edge opens the tab list', (
    tester,
  ) async {
    await _show(tester, await _workspace(['a.pdf', 'b.pdf']));
    final content = _content(tester);
    final tabs = find.byKey(const Key('workspace-tabs'));

    // A drag that starts away from the edge strip stays with the document.
    await tester.dragFrom(content.center, const Offset(200, 0));
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);
    // So does an edge drag outside the middle band (system back gesture).
    await tester.dragFrom(
      Offset(content.left + 4, content.top + 8),
      const Offset(200, 0),
    );
    await tester.pumpAndSettle();
    expect(tabs, findsNothing);

    await tester.dragFrom(
      Offset(content.left + 8, content.center.dy),
      const Offset(120, 0),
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

  testWidgets('Android keeps the system back gesture outside the edge strip', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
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
    final rects = (exclusion.last.arguments as List).cast<List<dynamic>>();
    // Only the left strip: the thumbnail strip needs a loaded document.
    expect(rects, hasLength(1));
    final ratio = tester.view.devicePixelRatio;
    final height = (rects.single[3] as num) - (rects.single[1] as num);
    expect(height / ratio, lessThanOrEqualTo(160));
    expect(((rects.single[2] as num) - (rects.single[0] as num)) / ratio, 24);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(calls.last.method, 'setGestureExclusion');
    expect(calls.last.arguments, isEmpty);
  });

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
