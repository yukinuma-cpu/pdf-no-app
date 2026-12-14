import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/editor/edit_autosave.dart';
import 'package:pdf_no_app/history/history_repository.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/workspace/workspace_store.dart';
import 'package:pdfrx/pdfrx.dart';

import 'acceptance_support.dart';

List<int> _samplePdf({bool withOutline = false}) {
  const pageCount = 3;
  final kids = [for (var i = 0; i < pageCount; i++) '${4 + i * 2} 0 R'];
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R ${withOutline ? '/Outlines 10 0 R' : ''} >>',
    '<< /Type /Pages /Kids [${kids.join(' ')}] /Count $pageCount >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  for (var page = 1; page <= pageCount; page++) {
    final text = 'BT /F1 24 Tf 32 340 Td (Hello page $page) Tj ET\n';
    final streamId = 3 + page * 2;
    objects.add(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] '
      '/Resources << /Font << /F1 3 0 R >> >> /Contents $streamId 0 R >>',
    );
    objects.add('<< /Length ${text.length} >>\nstream\n${text}endstream');
  }
  if (withOutline) {
    objects.addAll([
      '<< /Type /Outlines /First 11 0 R /Last 11 0 R /Count 1 >>',
      '<< /Title (Go to page 3) /Parent 10 0 R /Dest [8 0 R /Fit] >>',
    ]);
  }
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(pdf.length);
    pdf.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write(
    'trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return ascii.encode(pdf.toString());
}

class _LocalFileSelection extends FileAccess {
  const _LocalFileSelection(this.document);

  final PickedDocument document;

  @override
  Future<List<PickedDocument>> pickPdfs({bool multiple = true}) async => [
    document,
  ];
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // iOS のカーソルはフェード・アニメーションで常にフレームを要求し、
  // 検索欄にフォーカスがある間 settle() が終わらない（2026-12-10 CI で再発）。
  EditableText.debugDeterministicCursor = true;
  setUpAll(() => bounded(initRust(), 'Rust initialization'));

  testWidgets('restores the saved tabs and page after rebuilding the app', (
    tester,
  ) async {
    final directory = await bounded(
      Directory.systemTemp.createTemp('workspace-restore'),
      'create fixture directory',
    );
    addTearDown(
      () => bounded(directory.delete(recursive: true), 'delete fixtures'),
    );
    final bytes = Uint8List.fromList(_samplePdf());
    final access = FakeFileAccess();
    final selections = <PickedDocument>[];
    for (final name in ['first.pdf', 'second.pdf']) {
      final file = File('${directory.path}/$name');
      await bounded(file.writeAsBytes(bytes), 'write $name');
      access.files[file.path] = bytes;
      selections.add(
        PickedDocument(documentKey: file.uri.toString(), displayName: name),
      );
    }
    access.nextSelection = selections;
    JsonWorkspaceStore store() =>
        JsonWorkspaceStore(File('${directory.path}/workspace.json'));
    PdfNoApp app() => PdfNoApp(
      locale: const Locale('ja'),
      services: AppServices(
        history: InMemoryHistoryRepository(),
        fileAccess: access,
        settings: InMemorySettingsStore(),
        workspaceStore: store(),
      ),
    );
    await bounded(tester.pumpWidget(app()), 'mount app');
    expect(
      await pumpUntil(tester, 'startup completes', () {
        final button = find.byKey(const Key('open-files'));
        return button.evaluate().isNotEmpty &&
            tester.widget<FilledButton>(button).onPressed != null;
      }),
      isTrue,
    );
    await tap(tester, find.byKey(const Key('open-files')));
    await waitFor(tester, find.text('1 / 3'));
    await settle(tester);
    await tap(tester, find.byTooltip('サムネイル'));
    await waitFor(tester, find.byKey(const Key('reader-thumbnails')));
    await settle(tester);
    await tap(tester, find.text('3'));
    await waitFor(tester, find.text('3 / 3'));
    expect(
      await pumpUntil(tester, 'two tabs and page 3 saved', () async {
        final snapshot = await store().load();
        final views = snapshot?.workspace.allViews.toList();
        return views?.length == 2 && views!.last.page == 2;
      }),
      isTrue,
    );
    await bounded(tester.pumpWidget(const SizedBox.shrink()), 'unmount app');
    expect(
      await pumpUntil(
        tester,
        'release old handles',
        () => access.openHandles.isEmpty,
      ),
      isTrue,
    );

    await bounded(tester.pumpWidget(app()), 'rebuild app');
    final resume = find.text('続きから（2 タブ）');
    await waitFor(tester, resume);
    await tap(tester, resume);
    await waitFor(tester, find.text('3 / 3'));
    expect(find.byType(InputChip), findsNWidgets(2));
    await tap(tester, find.text('first.pdf'));
    await waitFor(tester, find.text('1 / 3'));
    await bounded(
      tester.pumpWidget(const SizedBox.shrink()),
      'unmount restored app',
    );
    expect(
      await pumpUntil(
        tester,
        'release restored handles',
        () => access.openHandles.isEmpty,
      ),
      isTrue,
    );
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('workspace renders, searches and navigates a real PDF', (
    tester,
  ) async {
    final directory = await bounded(
      Directory.systemTemp.createTemp('viewer-flow'),
      'create fixture directory',
    );
    addTearDown(
      () => bounded(
        directory.delete(recursive: true),
        'delete fixture directory',
      ),
    );
    final file = File('${directory.path}/view.pdf');
    final other = File('${directory.path}/other.pdf');
    final bytes = _samplePdf(withOutline: true);
    await bounded(file.writeAsBytes(bytes), 'write view.pdf');
    await bounded(other.writeAsBytes(bytes), 'write other.pdf');
    final key = file.uri.toString();
    final access = FakeFileAccess()
      ..files[file.path] = Uint8List.fromList(bytes)
      ..files[other.path] = Uint8List.fromList(bytes)
      ..nextSelection = [
        PickedDocument(
          documentKey: other.uri.toString(),
          displayName: 'other.pdf',
        ),
        PickedDocument(documentKey: key, displayName: 'view.pdf'),
      ];
    final settings = JsonSettingsStore(File('${directory.path}/layout.json'));
    const history = RustHistoryRepository();
    await bounded(
      history.open('${directory.path}/history.sqlite3'),
      'open history database',
    );
    await bounded(
      tester.pumpWidget(
        PdfNoApp(
          locale: const Locale('ja'),
          services: AppServices(
            history: history,
            fileAccess: access,
            settings: settings,
          ),
        ),
      ),
      'mount app',
    );
    await tap(tester, find.byKey(const Key('open-files')));
    PdfViewerController? activeController() =>
        tester.widget<PdfViewer>(find.byType(PdfViewer)).controller;
    bool pageIsVisible(int page) {
      final label = find.text('$page / 3').hitTestable();
      if (label.evaluate().length != 1) return false;
      final controller = activeController();
      return controller != null &&
          controller.isReady &&
          controller.pageNumber == page;
    }

    Future<void> waitForPage(int page) async {
      expect(
        await pumpUntil(tester, 'viewer displays page $page / 3', () {
          return pageIsVisible(page);
        }),
        isTrue,
        reason: 'Expected the viewer and toolbar to display page $page / 3',
      );
    }

    await waitForPage(1);
    await settle(tester);

    expect(find.widgetWithText(InputChip, 'other.pdf'), findsOneWidget);
    expect(find.widgetWithText(InputChip, 'view.pdf'), findsOneWidget);
    final screenshot = await screenshots(tester);
    final viewer = tester.widget<PdfViewer>(find.byType(PdfViewer));
    final page = viewer.controller!.document.pages.first;
    final bitmap = await bounded(
      page.render(backgroundColor: 0xffffffff),
      'render fixture page with PDFium',
    );
    if (bitmap == null) fail('PDFium did not render the fixture page');
    try {
      final pixels = bitmap.pixels;
      expect(pixels.length, bitmap.width * bitmap.height * 4);
      final blue = Iterable<int>.generate(
        pixels.length ~/ 4,
        (index) => pixels[index * 4],
      );
      expect(blue.any((channel) => channel < 128), isTrue);
    } finally {
      bitmap.dispose();
    }
    await screenshot('viewer');

    // Track the active text input client and keep the native IME from racing
    // the editing state injected by enterText on the device.
    tester.testTextInput.register();
    addTearDown(tester.testTextInput.unregister);
    await tap(tester, find.byTooltip('テキスト検索'));
    // 検索欄にフォーカスがある間、iOS ではキーボード表示に伴うフレームが続き
    // settle() が終わらないことがある（決定的カーソルでも再発）。欄の出現だけを待つ。
    final searchField = find.byType(TextField).hitTestable();
    await waitFor(tester, searchField);
    await bounded(
      tester.enterText(searchField, 'page 2'),
      'enter search query',
    );
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      'page 2',
    );
    await waitFor(tester, find.text('1 / 1 件'));
    await waitForPage(2);
    await screenshot('viewer-search');
    await tap(tester, find.byTooltip('検索を閉じる'));

    ReadingPosition? position;
    final saved = await pumpUntil(
      tester,
      'page 2 displayed and saved',
      () async {
        position = await history.readingPosition(docKey: key);
        return position?.page == 1 && pageIsVisible(2);
      },
      timeout: const Duration(seconds: 8),
    );
    if (!saved) {
      debugPrint(
        'Last saved position: page=${position?.page}, zoom=${position?.zoom}',
      );
    }
    expect(saved, isTrue);
    expect(position?.page, 1);
    final opens = await bounded(
      history.timeline(limit: 5),
      'read history timeline',
    );
    expect(opens.where((entry) => entry.docKey == key), hasLength(1));

    await tap(tester, find.byTooltip('目次'));
    await settle(tester);
    await waitFor(tester, find.text('Go to page 3').hitTestable());
    await screenshot('viewer-outline');
    await tap(tester, find.text('Go to page 3'));
    await waitForPage(3);
    await tap(tester, find.byTooltip('サムネイル'));
    await waitFor(tester, find.byKey(const Key('reader-thumbnails')));
    await settle(tester);
    expect(find.byType(PdfPageView), findsWidgets);
    await screenshot('viewer-thumbnails');
    await tap(tester, find.text('2'));
    await waitForPage(2);
    await settle(tester);

    final firstController = activeController()!;
    final selection = firstController.textSelectionDelegate;
    // ページ移動直後はテキスト層の読み込みが終わっておらず、選択が空になることが
    // ある（Android タブレットのエミュレータで発生）。読み込みを待って取り直す。
    await bounded(
      firstController.document.pages[1].loadText(),
      'load page 2 text',
    );
    // 選択したテキストそのものは必ず検証する。クリップボードの読み取りは、
    // Android 10 以降では入力フォーカスを持つアプリにしか許されず、ヘッドレスの
    // エミュレータでは null になることがある（2026-12-10 Nexus 7 で再現）。
    // その場合だけ、クリップボードの中身の照合を記録付きで省く。
    var selected = '';
    String? copied;
    for (var attempt = 0; attempt < 5; attempt++) {
      await bounded(selection.selectAllText(), 'select PDF text');
      selected = await bounded(
        selection.getSelectedText(),
        'read selected text',
      );
      if (!selected.contains('Hello page 2')) {
        await bounded(selection.clearTextSelection(), 'clear selection');
        await tester.pump(const Duration(milliseconds: 500));
        await settle(tester);
        continue;
      }
      expect(
        await bounded(selection.copyTextSelection(), 'copy PDF text'),
        isTrue,
      );
      copied = (await bounded(
        Clipboard.getData(Clipboard.kTextPlain),
        'read copied text',
      ))?.text;
      if (copied != null) break;
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(selected, contains('Hello page 2'));
    if (copied == null && Platform.isAndroid) {
      debugPrint('クリップボードを読めない環境のため、コピー内容の照合を省略');
    } else {
      expect(copied, contains('Hello page 2'));
    }
    await bounded(selection.clearTextSelection(), 'clear selection');
    await bounded(
      firstController.goToPage(pageNumber: 3, duration: Duration.zero),
      'return to page 3',
    );
    await waitFor(tester, find.text('3 / 3'));
    await bounded(
      firstController.setZoom(
        firstController.centerPosition,
        firstController.currentZoom * 1.5,
        duration: Duration.zero,
      ),
      'set viewer zoom',
    );
    await settle(tester);
    final savedZoom = firstController.currentZoom;

    await tap(tester, find.text('other.pdf'));
    await waitFor(tester, find.text('1 / 3'));
    expect(find.byType(PdfViewer), findsOneWidget);
    expect(access.openHandles.values, containsAll([other.path, file.path]));
    await tap(tester, find.text('view.pdf'));
    await waitFor(tester, find.text('3 / 3'));
    expect(find.byType(PdfViewer), findsOneWidget);
    expect(activeController(), isNot(same(firstController)));
    expect(activeController()!.currentZoom, closeTo(savedZoom, 0.01));

    await tap(tester, find.byTooltip('ワークスペースの表示と操作'));
    await settle(tester);
    await tap(tester, find.text('表示設定'));
    await settle(tester);
    await tap(tester, find.text('システム'));
    await settle(tester);
    await tap(tester, find.text('ダーク').last);
    await settle(tester);
    await tap(tester, find.text('ページ色を反転'));
    await settle(tester);
    await bounded(tester.binding.handlePopRoute(), 'dismiss route');
    await settle(tester);
    expect(
      Theme.of(tester.element(find.byType(PdfViewer))).brightness,
      Brightness.dark,
    );
    final display = await bounded(
      settings.loadDisplaySettings(),
      'read display settings',
    );
    expect(display.theme, AppTheme.dark);
    expect(display.invertPages, isTrue);
    await screenshot('viewer-dark');

    await tap(tester, find.byTooltip('全画面'));
    await settle(tester);
    expect(find.byType(AppBar), findsNothing);
    await tap(tester, find.byTooltip('全画面を終了'));
    await settle(tester);
    expect(find.byType(AppBar), findsOneWidget);
    final tab = find.ancestor(
      of: find.text('view.pdf'),
      matching: find.byType(InputChip),
    );
    await tap(
      tester,
      find.descendant(of: tab, matching: find.byTooltip('タブを閉じる')),
    );
    await pumpUntil(
      tester,
      'release view.pdf',
      () => !access.openHandles.containsValue(file.path),
      timeout: const Duration(seconds: 8),
    );
    expect(access.openHandles.containsValue(file.path), isFalse);
    final closedPosition = await bounded(
      history.readingPosition(docKey: key),
      'read position after close',
    );
    expect(closedPosition?.page, 2);
    await bounded(tester.pumpWidget(const SizedBox.shrink()), 'unmount app');
    await settle(tester);
  }, timeout: const Timeout(Duration(minutes: 3)));

  for (final (axis, label) in [
    ('horizontal', '左右に分割'),
    ('vertical', '上下に分割'),
  ]) {
    testWidgets('same PDF shows independent pages in a $axis split', (
      tester,
    ) async {
      final directory = await bounded(
        Directory.systemTemp.createTemp('split-view'),
        'create split fixtures',
      );
      addTearDown(
        () =>
            bounded(directory.delete(recursive: true), 'delete split fixtures'),
      );
      final file = File('${directory.path}/split.pdf');
      final bytes = Uint8List.fromList(_samplePdf());
      await bounded(file.writeAsBytes(bytes), 'write split fixture');
      final access = FakeFileAccess()
        ..files[file.path] = bytes
        ..nextSelection = [
          PickedDocument(
            documentKey: file.uri.toString(),
            displayName: 'split.pdf',
          ),
        ];
      await bounded(
        tester.pumpWidget(
          PdfNoApp(
            locale: const Locale('ja'),
            services: AppServices(
              history: InMemoryHistoryRepository(),
              fileAccess: access,
              settings: InMemorySettingsStore(),
            ),
          ),
        ),
        'mount split app',
      );
      final open = find.byKey(const Key('open-files')).hitTestable();
      expect(
        await pumpUntil(
          tester,
          'open button enabled',
          () =>
              open.evaluate().isNotEmpty &&
              tester.widget<FilledButton>(open).onPressed != null,
        ),
        isTrue,
      );
      await tap(tester, open);
      await waitFor(tester, find.text('1 / 3'));
      final screenshot = await screenshots(tester);

      Future<void> workspaceAction(String action) async {
        await chooseMenuItem(tester, find.byTooltip('ワークスペースの表示と操作'), action);
        await settle(tester);
      }

      final viewers = find.byType(PdfViewer);
      List<PdfViewerController> controllers() => [
        for (final viewer in tester.widgetList<PdfViewer>(viewers))
          if (viewer.controller case final controller? when controller.isReady)
            controller,
      ];
      Future<void> waitForViewers(int count) async {
        expect(
          await pumpUntil(
            tester,
            '$count ready PDF viewers',
            () =>
                viewers.evaluate().length == count &&
                controllers().length == count &&
                controllers().every((controller) => controller.pageCount == 3),
          ),
          isTrue,
        );
      }

      await workspaceAction(label);
      await waitForViewers(2);
      final first = tester.getRect(viewers.at(0));
      final second = tester.getRect(viewers.at(1));
      expect(first.overlaps(second), isFalse);
      expect(
        axis == 'horizontal'
            ? second.left > first.right
            : second.top > first.bottom,
        isTrue,
      );
      final [original, duplicate] = controllers();
      // 狭い分割ペインでは複数ページが同時に見え、中央のページが 1 とは限らない。
      // 独立性は「2 つ目の操作で 1 つ目のページが変わらないこと」で確認する。
      final originalPage = original.pageNumber;
      await bounded(
        duplicate.goToPage(pageNumber: 3, duration: Duration.zero),
        'navigate only the second pane',
      );
      expect(
        await pumpUntil(
          tester,
          'first pane unchanged and second at page 3',
          () =>
              original.pageNumber == originalPage && duplicate.pageNumber == 3,
        ),
        isTrue,
      );
      expect(access.openHandles.values, [file.path]);
      await screenshot('workspace-split-$axis');

      if (axis == 'horizontal') {
        await workspaceAction('フローティングで開く');
        await waitForViewers(3);
        final floating = controllers().last;
        final sharedDocument = floating.document;
        final secondPage = floating.layout.pageLayouts[1];
        await bounded(
          floating.goToPosition(
            documentOffset: secondPage.topLeft + const Offset(32, 48),
            zoom: floating.currentZoom * 2,
          ),
          'zoom and scroll within the floating PDF',
        );
        await bounded(tester.pump(), 'report floating position');
        final floatingPage = floating.pageNumber;
        final floatingZoom = floating.currentZoom;
        final floatingOffset = floating.visibleRect.topLeft;
        final minimize = find.byIcon(Icons.minimize).hitTestable();
        await waitFor(tester, minimize);
        await screenshot('workspace-floating');
        await tap(tester, minimize);
        await waitForViewers(2);
        expect(floating.isReady, isFalse);
        expect(original.document, same(sharedDocument));
        expect(duplicate.document, same(sharedDocument));
        expect(access.openHandles.values, [file.path]);
        await workspaceAction('フローティングを復元: split.pdf');
        await waitForViewers(3);
        expect(
          await pumpUntil(tester, 'floating viewport restored', () {
            final restored = controllers().last;
            return restored != floating &&
                restored.pageNumber == floatingPage &&
                (restored.currentZoom - floatingZoom).abs() < 0.001 &&
                (restored.visibleRect.topLeft - floatingOffset).distance < 0.1;
          }),
          isTrue,
        );
        expect(controllers().last.document, same(sharedDocument));
        // 復元でペインの寸法が変わると、中央に来るページ（pageNumber）は
        // 元ペインでも変わり得る。2つ目のペインの移動先が保たれ、
        // 元ペインが連動していないことを確認する。
        expect(duplicate.pageNumber, 3);
        expect(original.pageNumber, isNot(3));
      }

      await bounded(
        tester.pumpWidget(const SizedBox.shrink()),
        'unmount split app',
      );
      expect(
        await pumpUntil(
          tester,
          'release split document handles',
          () => access.openHandles.isEmpty,
        ),
        isTrue,
      );
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  testWidgets(
    'organizer saves and reloads a rotated, reordered PDF',
    (tester) async {
      final directory = await bounded(
        Directory.systemTemp.createTemp('page-organizer-test'),
        'create fixture directory',
      );
      addTearDown(
        () => bounded(directory.delete(recursive: true), 'delete fixture'),
      );
      final file = File('${directory.path}/organize.pdf');
      await bounded(file.writeAsBytes(_samplePdf()), 'write three-page PDF');
      final drafts = EditDraftStore(
        directory,
        recover: ({workspace}) async => [],
      );
      final access = _LocalFileSelection(
        PickedDocument(
          documentKey: file.uri.toString(),
          displayName: 'organize.pdf',
        ),
      );
      await bounded(
        tester.pumpWidget(
          PdfNoApp(
            locale: const Locale('ja'),
            services: AppServices(
              history: InMemoryHistoryRepository(),
              settings: InMemorySettingsStore(),
              fileAccess: access,
              editDrafts: drafts,
            ),
          ),
        ),
        'mount app',
      );

      final open = find.byKey(const Key('open-files'));
      await waitFor(tester, open);
      await tap(tester, open);

      PdfViewerController? readyViewer() {
        final target = find.byType(PdfViewer);
        if (target.evaluate().length != 1) return null;
        final controller = tester.widget<PdfViewer>(target).controller;
        return controller?.isReady == true ? controller : null;
      }

      expect(
        await pumpUntil(
          tester,
          'three-page viewer',
          () => readyViewer()?.pageCount == 3,
        ),
        isTrue,
      );
      final before = readyViewer()!;
      await bounded(
        before.goToPage(pageNumber: 3, duration: Duration.zero),
        'navigate to page 3',
      );
      expect(
        await pumpUntil(
          tester,
          'viewing original page 3',
          () => before.pageNumber == 3,
        ),
        isTrue,
      );
      await chooseMenuItem(tester, find.byTooltip('文書の操作'), 'ページを整理');

      Finder page(int id) => find.byKey(ValueKey('organizer-page-$id'));
      await waitFor(tester, page(1).hitTestable());
      await tap(tester, page(1));
      await waitFor(tester, find.text('3 ページ · 1 選択'));
      await tap(tester, find.byTooltip('削除'));
      final confirmDelete = find.widgetWithText(FilledButton, '削除');
      await waitFor(tester, confirmDelete.hitTestable());
      await tap(tester, confirmDelete);
      await waitFor(tester, find.text('2 ページ · 0 選択'));

      await tap(tester, page(2));
      await waitFor(tester, find.text('2 ページ · 1 選択'));
      await tap(tester, find.byTooltip('右に回転'));
      await bounded(tester.pump(), 'apply page rotation');
      final handle = find.byKey(const ValueKey('organizer-drag-2'));
      final delta =
          tester.getCenter(page(0)).dy - tester.getCenter(handle).dy + 8;
      final gesture = await bounded(
        tester.startGesture(tester.getCenter(handle)),
        'start drag',
      );
      await bounded(gesture.moveBy(const Offset(0, -24)), 'activate drag');
      await bounded(tester.pump(), 'draw drag proxy');
      await bounded(
        gesture.moveBy(Offset(0, delta + 24)),
        'move page 3 above page 1',
      );
      await bounded(
        tester.pump(const Duration(milliseconds: 300)),
        'draw reordered list',
      );
      await bounded(gesture.up(), 'drop page');
      await waitFor(tester, find.text('1 ページ\n元のページ 3'));

      // The organizer owns unsaved edits and its preview while the reader is
      // covered. Memory pressure must leave both the editor and its work alive.
      final editor = find.byType(EditActivity);
      final tracker = tester.widget<EditActivity>(editor).autosave!;
      tester.binding.handleMemoryPressure();
      await bounded(tester.pump(), 'handle memory pressure during editing');
      expect(find.text('1 ページ\n元のページ 3'), findsOneWidget);
      expect(tester.widget<EditActivity>(editor).autosave, same(tracker));
      await bounded(tracker.flush(), 'flush the surviving autosave tracker');
      final draft = (await bounded(
        drafts.drafts(),
        'read autosaved edit',
      )).single;
      expect(draft.documentKey, file.uri.toString());
      expect(
        await bounded(file.readAsBytes(), 'read original PDF'),
        _samplePdf(),
      );

      await tap(tester, find.byTooltip('保存'));
      await waitFor(tester, find.text('上書き保存'));
      await tap(tester, find.text('上書き保存'));
      final confirmSave = find.widgetWithText(FilledButton, '上書き保存');
      await waitFor(tester, confirmSave.hitTestable());
      await tap(tester, confirmSave);

      expect(
        await pumpUntil(tester, 'reloaded viewer at the moved page', () {
          final viewer = readyViewer();
          return viewer != null &&
              viewer != before &&
              viewer.pageCount == 2 &&
              viewer.pageNumber == 1 &&
              viewer.document.pages.every((page) => page.isLoaded);
        }),
        isTrue,
      );
      final after = readyViewer()!;
      final pages = after.document.pages;
      expect(pages[0].rotation, PdfPageRotation.clockwise90);
      expect(pages[1].rotation, PdfPageRotation.none);
      expect(
        (await bounded(pages[0].loadText(), 'read saved first page'))?.fullText,
        contains('Hello page 3'),
      );
      expect(
        (await bounded(
          pages[1].loadText(),
          'read saved second page',
        ))?.fullText,
        contains('Hello page 1'),
      );
      await bounded(tester.pumpWidget(const SizedBox.shrink()), 'unmount app');
      await settle(tester);
    },
    skip: !Platform.isAndroid && !Platform.isIOS,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
