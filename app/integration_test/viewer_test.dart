import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/history_repository.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/src/rust/frb_generated.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/workspace/workspace_store.dart';
import 'package:pdfrx/pdfrx.dart';

List<int> _samplePdf() {
  const pageCount = 3;
  final kids = [for (var i = 0; i < pageCount; i++) '${4 + i * 2} 0 R'];
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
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

const _stepTimeout = Duration(seconds: 10);

void _logTimeout(String step) {
  final labels = find
      .byType(Text)
      .evaluate()
      .map((element) => (element.widget as Text).data)
      .whereType<String>();
  final pages = labels.where(RegExp(r'^\d+ / \d+$').hasMatch).toList();
  final snackBars = find
      .descendant(of: find.byType(SnackBar), matching: find.byType(Text))
      .evaluate()
      .map((element) => (element.widget as Text).data)
      .toList();
  final viewers = find.byType(PdfViewer).evaluate().map((element) {
    final controller = (element.widget as PdfViewer).controller;
    return controller != null && controller.isReady
        ? '${controller.pageNumber} / ${controller.pageCount}, zoom=${controller.currentZoom}'
        : 'loading';
  }).toList();
  final tabs = find.byType(InputChip).evaluate().map((element) {
    final chip = element.widget as InputChip;
    return '${(chip.label as Text).data} (selected=${chip.selected})';
  }).toList();
  debugPrint(
    'Viewer timeout ($step): page labels=$pages, controllers=$viewers, '
    'tabs=$tabs, SnackBars=$snackBars, labels=${labels.toList()}',
  );
}

Future<T> _bounded<T>(Future<T> future, String step) => future.timeout(
  _stepTimeout,
  onTimeout: () {
    _logTimeout(step);
    throw TimeoutException(step, _stepTimeout);
  },
);

Future<bool> _pumpUntil(
  WidgetTester tester,
  String step,
  FutureOr<bool> Function() done, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  final elapsed = Stopwatch()..start();
  do {
    final remaining = timeout - elapsed.elapsed;
    if (remaining <= Duration.zero) break;
    try {
      await tester.pump(const Duration(milliseconds: 100)).timeout(remaining);
      final remainingAfterPump = timeout - elapsed.elapsed;
      if (remainingAfterPump <= Duration.zero) break;
      if (await Future.sync(done).timeout(remainingAfterPump)) return true;
    } on TimeoutException {
      break;
    }
  } while (elapsed.elapsed < timeout);
  _logTimeout(step);
  return false;
}

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  await _pumpUntil(
    tester,
    finder.describeMatch(Plurality.one),
    () => finder.evaluate().isNotEmpty,
  );
  expect(finder, findsOneWidget);
}

Future<void> _tap(WidgetTester tester, Finder target) =>
    _bounded(tester.tap(target), 'tap ${target.describeMatch(Plurality.one)}');

Future<void> _settle(WidgetTester tester) async {
  expect(
    await _pumpUntil(
      tester,
      'scheduled frames to settle',
      () => !tester.binding.hasScheduledFrame,
      timeout: _stepTimeout,
    ),
    isTrue,
    reason: 'Scheduled frames did not settle within $_stepTimeout',
  );
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => _bounded(RustLib.init(), 'Rust initialization'));

  testWidgets('restores the saved tabs and page after rebuilding the app', (
    tester,
  ) async {
    final directory = await _bounded(
      Directory.systemTemp.createTemp('workspace-restore'),
      'create fixture directory',
    );
    addTearDown(
      () => _bounded(directory.delete(recursive: true), 'delete fixtures'),
    );
    final bytes = Uint8List.fromList(_samplePdf());
    final access = FakeFileAccess();
    final selections = <PickedDocument>[];
    for (final name in ['first.pdf', 'second.pdf']) {
      final file = File('${directory.path}/$name');
      await _bounded(file.writeAsBytes(bytes), 'write $name');
      access.files[file.path] = bytes;
      selections.add(
        PickedDocument(documentKey: file.uri.toString(), displayName: name),
      );
    }
    access.nextSelection = selections;
    JsonWorkspaceStore store() =>
        JsonWorkspaceStore(File('${directory.path}/workspace.json'));
    PdfNoApp app() => PdfNoApp(
      services: AppServices(
        history: InMemoryHistoryRepository(),
        fileAccess: access,
        settings: InMemorySettingsStore(),
        workspaceStore: store(),
      ),
    );
    await _bounded(tester.pumpWidget(app()), 'mount app');
    expect(
      await _pumpUntil(tester, 'startup completes', () {
        final button = find.byKey(const Key('open-files'));
        return button.evaluate().isNotEmpty &&
            tester.widget<FilledButton>(button).onPressed != null;
      }),
      isTrue,
    );
    await _tap(tester, find.byKey(const Key('open-files')));
    await _waitFor(tester, find.text('1 / 3'));
    await _settle(tester);
    await _tap(tester, find.byTooltip('サムネイル'));
    await _waitFor(tester, find.byKey(const Key('reader-thumbnails')));
    await _settle(tester);
    await _tap(tester, find.text('3'));
    await _waitFor(tester, find.text('3 / 3'));
    expect(
      await _pumpUntil(tester, 'two tabs and page 3 saved', () async {
        final snapshot = await store().load();
        final views = snapshot?.workspace.allViews.toList();
        return views?.length == 2 && views!.last.page == 2;
      }),
      isTrue,
    );
    await _bounded(tester.pumpWidget(const SizedBox.shrink()), 'unmount app');
    expect(
      await _pumpUntil(
        tester,
        'release old handles',
        () => access.openHandles.isEmpty,
      ),
      isTrue,
    );

    await _bounded(tester.pumpWidget(app()), 'rebuild app');
    final resume = find.text('続きから（2 タブ）');
    await _waitFor(tester, resume);
    await _tap(tester, resume);
    await _waitFor(tester, find.text('3 / 3'));
    expect(find.byType(InputChip), findsNWidgets(2));
    await _tap(tester, find.text('first.pdf'));
    await _waitFor(tester, find.text('1 / 3'));
    await _bounded(
      tester.pumpWidget(const SizedBox.shrink()),
      'unmount restored app',
    );
    expect(
      await _pumpUntil(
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
    final directory = await _bounded(
      Directory.systemTemp.createTemp('viewer-flow'),
      'create fixture directory',
    );
    addTearDown(
      () => _bounded(
        directory.delete(recursive: true),
        'delete fixture directory',
      ),
    );
    final file = File('${directory.path}/view.pdf');
    final other = File('${directory.path}/other.pdf');
    final bytes = _samplePdf();
    await _bounded(file.writeAsBytes(bytes), 'write view.pdf');
    await _bounded(other.writeAsBytes(bytes), 'write other.pdf');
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
    await _bounded(
      history.open('${directory.path}/history.sqlite3'),
      'open history database',
    );
    await _bounded(
      tester.pumpWidget(
        PdfNoApp(
          services: AppServices(
            history: history,
            fileAccess: access,
            settings: settings,
          ),
        ),
      ),
      'mount app',
    );
    await _tap(tester, find.byKey(const Key('open-files')));
    await _waitFor(tester, find.text('1 / 3'));
    await _settle(tester);

    var screenshotReady = !Platform.isAndroid;
    if (Platform.isAndroid) {
      try {
        await _bounded(
          binding.convertFlutterSurfaceToImage(),
          'convert screenshot surface',
        );
        await _settle(tester);
        screenshotReady = true;
      } catch (error) {
        debugPrint('スクリーンショットの初期化: $error');
      }
    }
    Future<void> screenshot(String name) async {
      if (!screenshotReady) return;
      try {
        await _bounded(binding.takeScreenshot(name), 'take screenshot $name');
      } catch (error) {
        debugPrint('スクリーンショット $name: $error');
      }
    }

    await _tap(tester, find.byTooltip('テキスト検索'));
    await _settle(tester);
    await _bounded(
      tester.enterText(find.byType(TextField), 'page 2'),
      'enter search query',
    );
    await _waitFor(tester, find.text('2 / 3'));
    await _waitFor(tester, find.text('1 / 1 件'));
    await screenshot('viewer-search');
    await _tap(tester, find.byTooltip('検索を閉じる'));
    await _settle(tester);

    ReadingPosition? position;
    final saved = await _pumpUntil(tester, 'history page 1', () async {
      position = await history.readingPosition(docKey: key);
      return position?.page == 1;
    }, timeout: const Duration(seconds: 8));
    if (!saved) {
      debugPrint(
        'Last saved position: page=${position?.page}, zoom=${position?.zoom}',
      );
    }
    expect(position?.page, 1);
    expect(find.text('2 / 3'), findsOneWidget);
    final opens = await _bounded(
      history.timeline(limit: 5),
      'read history timeline',
    );
    expect(opens.where((entry) => entry.docKey == key), hasLength(1));

    await _tap(tester, find.byTooltip('目次'));
    await _settle(tester);
    await _waitFor(tester, find.text('目次はありません'));
    await _bounded(tester.binding.handlePopRoute(), 'dismiss route');
    await _settle(tester);

    await _tap(tester, find.byTooltip('サムネイル'));
    await _waitFor(tester, find.byKey(const Key('reader-thumbnails')));
    await _settle(tester);
    expect(find.byType(PdfPageView), findsWidgets);
    await screenshot('viewer-thumbnails');
    await _tap(tester, find.text('3'));
    await _waitFor(tester, find.text('3 / 3'));
    await _settle(tester);

    PdfViewerController activeController() =>
        tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    final firstController = activeController();
    await _bounded(
      firstController.setZoom(
        firstController.centerPosition,
        firstController.currentZoom * 1.5,
        duration: Duration.zero,
      ),
      'set viewer zoom',
    );
    await _settle(tester);
    final savedZoom = firstController.currentZoom;

    await _tap(tester, find.text('other.pdf'));
    await _waitFor(tester, find.text('1 / 3'));
    expect(find.byType(PdfViewer), findsOneWidget);
    expect(access.openHandles.values, containsAll([other.path, file.path]));
    await _tap(tester, find.text('view.pdf'));
    await _waitFor(tester, find.text('3 / 3'));
    expect(find.byType(PdfViewer), findsOneWidget);
    expect(activeController(), isNot(same(firstController)));
    expect(activeController().currentZoom, closeTo(savedZoom, 0.01));

    await _tap(tester, find.byTooltip('ワークスペースの表示と操作'));
    await _settle(tester);
    await _tap(tester, find.text('表示設定'));
    await _settle(tester);
    await _tap(tester, find.text('システム'));
    await _settle(tester);
    await _tap(tester, find.text('ダーク').last);
    await _settle(tester);
    await _tap(tester, find.text('ページ色を反転'));
    await _settle(tester);
    await _bounded(tester.binding.handlePopRoute(), 'dismiss route');
    await _settle(tester);
    expect(
      Theme.of(tester.element(find.byType(PdfViewer))).brightness,
      Brightness.dark,
    );
    final display = await _bounded(
      settings.loadDisplaySettings(),
      'read display settings',
    );
    expect(display.theme, AppTheme.dark);
    expect(display.invertPages, isTrue);
    await screenshot('viewer-dark');

    await _tap(tester, find.byTooltip('全画面'));
    await _settle(tester);
    expect(find.byType(AppBar), findsNothing);
    await _tap(tester, find.byTooltip('全画面を終了'));
    await _settle(tester);
    expect(find.byType(AppBar), findsOneWidget);
    final tab = find.ancestor(
      of: find.text('view.pdf'),
      matching: find.byType(InputChip),
    );
    await _tap(
      tester,
      find.descendant(of: tab, matching: find.byTooltip('タブを閉じる')),
    );
    await _pumpUntil(
      tester,
      'release view.pdf',
      () => !access.openHandles.containsValue(file.path),
      timeout: const Duration(seconds: 8),
    );
    expect(access.openHandles.containsValue(file.path), isFalse);
    final closedPosition = await _bounded(
      history.readingPosition(docKey: key),
      'read position after close',
    );
    expect(closedPosition?.page, 2);
    await _bounded(tester.pumpWidget(const SizedBox.shrink()), 'unmount app');
    await _settle(tester);
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets(
    'organizer saves and reloads a rotated, reordered PDF',
    (tester) async {
      final directory = await _bounded(
        Directory.systemTemp.createTemp('page-organizer-test'),
        'create fixture directory',
      );
      addTearDown(
        () => _bounded(directory.delete(recursive: true), 'delete fixture'),
      );
      final file = File('${directory.path}/organize.pdf');
      await _bounded(file.writeAsBytes(_samplePdf()), 'write three-page PDF');
      final access = _LocalFileSelection(
        PickedDocument(
          documentKey: file.uri.toString(),
          displayName: 'organize.pdf',
        ),
      );
      await _bounded(
        tester.pumpWidget(
          PdfNoApp(
            services: AppServices(
              history: InMemoryHistoryRepository(),
              settings: InMemorySettingsStore(),
              fileAccess: access,
            ),
          ),
        ),
        'mount app',
      );

      final open = find.byKey(const Key('open-files'));
      await _waitFor(tester, open);
      await _tap(tester, open);

      PdfViewerController? readyViewer() {
        final target = find.byType(PdfViewer);
        if (target.evaluate().length != 1) return null;
        final controller = tester.widget<PdfViewer>(target).controller;
        return controller?.isReady == true ? controller : null;
      }

      expect(
        await _pumpUntil(
          tester,
          'three-page viewer',
          () => readyViewer()?.pageCount == 3,
        ),
        isTrue,
      );
      final before = readyViewer()!;
      await _bounded(
        before.goToPage(pageNumber: 3, duration: Duration.zero),
        'navigate to page 3',
      );
      expect(
        await _pumpUntil(
          tester,
          'viewing original page 3',
          () => before.pageNumber == 3,
        ),
        isTrue,
      );
      await _tap(tester, find.byTooltip('文書の操作'));
      await _waitFor(tester, find.text('ページを整理'));
      await _tap(tester, find.text('ページを整理'));

      Finder page(int id) => find.byKey(ValueKey('organizer-page-$id'));
      await _waitFor(tester, page(1).hitTestable());
      await _tap(tester, page(1));
      await _waitFor(tester, find.text('3 ページ · 1 選択'));
      await _tap(tester, find.byTooltip('削除'));
      final confirmDelete = find.widgetWithText(FilledButton, '削除');
      await _waitFor(tester, confirmDelete.hitTestable());
      await _tap(tester, confirmDelete);
      await _waitFor(tester, find.text('2 ページ · 0 選択'));

      await _tap(tester, page(2));
      await _waitFor(tester, find.text('2 ページ · 1 選択'));
      await _tap(tester, find.byTooltip('右に回転'));
      await _bounded(tester.pump(), 'apply page rotation');
      final handle = find.byKey(const ValueKey('organizer-drag-2'));
      final delta =
          tester.getCenter(page(0)).dy - tester.getCenter(handle).dy + 8;
      final gesture = await _bounded(
        tester.startGesture(tester.getCenter(handle)),
        'start drag',
      );
      await _bounded(gesture.moveBy(const Offset(0, -24)), 'activate drag');
      await _bounded(tester.pump(), 'draw drag proxy');
      await _bounded(
        gesture.moveBy(Offset(0, delta + 24)),
        'move page 3 above page 1',
      );
      await _bounded(
        tester.pump(const Duration(milliseconds: 300)),
        'draw reordered list',
      );
      await _bounded(gesture.up(), 'drop page');
      await _waitFor(tester, find.text('1 ページ\n元のページ 3'));

      await _tap(tester, find.byTooltip('保存'));
      await _waitFor(tester, find.text('上書き保存'));
      await _tap(tester, find.text('上書き保存'));
      final confirmSave = find.widgetWithText(FilledButton, '上書き');
      await _waitFor(tester, confirmSave.hitTestable());
      await _tap(tester, confirmSave);

      expect(
        await _pumpUntil(tester, 'reloaded viewer at the moved page', () {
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
        (await _bounded(
          pages[0].loadText(),
          'read saved first page',
        ))?.fullText,
        contains('Hello page 3'),
      );
      expect(
        (await _bounded(
          pages[1].loadText(),
          'read saved second page',
        ))?.fullText,
        contains('Hello page 1'),
      );
      await _bounded(tester.pumpWidget(const SizedBox.shrink()), 'unmount app');
      await _settle(tester);
    },
    skip: !Platform.isAndroid && !Platform.isIOS,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}
