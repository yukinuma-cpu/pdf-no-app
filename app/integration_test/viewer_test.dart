import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/src/rust/frb_generated.dart';
import 'package:pdf_no_app/ui/app.dart';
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

Future<void> _waitFor(WidgetTester tester, Finder finder) async {
  final deadline = DateTime.now().add(const Duration(seconds: 30));
  while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
    await tester.pump(const Duration(milliseconds: 100));
  }
  expect(finder, findsOneWidget);
}

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(RustLib.init);

  testWidgets('workspace renders, searches and navigates a real PDF', (
    tester,
  ) async {
    final directory = await Directory.systemTemp.createTemp('viewer-flow');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/view.pdf');
    final other = File('${directory.path}/other.pdf');
    final bytes = _samplePdf();
    await file.writeAsBytes(bytes);
    await other.writeAsBytes(bytes);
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
    await history.open('${directory.path}/history.sqlite3');
    await tester.pumpWidget(
      PdfNoApp(
        services: AppServices(
          history: history,
          fileAccess: access,
          settings: settings,
        ),
      ),
    );
    await tester.tap(find.byKey(const Key('open-files')));
    await _waitFor(tester, find.text('1 / 3'));
    await tester.pumpAndSettle();

    var screenshotReady = !Platform.isAndroid;
    if (Platform.isAndroid) {
      try {
        await binding.convertFlutterSurfaceToImage();
        await tester.pumpAndSettle();
        screenshotReady = true;
      } catch (error) {
        debugPrint('スクリーンショットの初期化: $error');
      }
    }
    Future<void> screenshot(String name) async {
      if (!screenshotReady) return;
      try {
        await binding.takeScreenshot(name);
      } catch (error) {
        debugPrint('スクリーンショット $name: $error');
      }
    }

    await tester.tap(find.byTooltip('テキスト検索'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'page 2');
    await _waitFor(tester, find.text('2 / 3'));
    await _waitFor(tester, find.text('1 / 1 件'));
    await screenshot('viewer-search');
    await tester.tap(find.byTooltip('検索を閉じる'));
    await tester.pumpAndSettle();

    final deadline = DateTime.now().add(const Duration(seconds: 8));
    ReadingPosition? position;
    do {
      await tester.pump(const Duration(milliseconds: 100));
      position = await history.readingPosition(docKey: key);
    } while (position?.page != 1 && DateTime.now().isBefore(deadline));
    expect(position?.page, 1);
    final opens = await history.timeline(limit: 5);
    expect(opens.where((entry) => entry.docKey == key), hasLength(1));

    await tester.tap(find.byTooltip('目次'));
    await tester.pumpAndSettle();
    await _waitFor(tester, find.text('目次はありません'));
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('サムネイル'));
    await _waitFor(tester, find.byKey(const Key('reader-thumbnails')));
    await tester.pumpAndSettle();
    expect(find.byType(PdfPageView), findsWidgets);
    await screenshot('viewer-thumbnails');
    await tester.tap(find.text('3'));
    await _waitFor(tester, find.text('3 / 3'));
    await tester.pumpAndSettle();

    PdfViewerController activeController() =>
        tester.widget<PdfViewer>(find.byType(PdfViewer)).controller!;
    final firstController = activeController();
    await firstController.setZoom(
      firstController.centerPosition,
      firstController.currentZoom * 1.5,
      duration: Duration.zero,
    );
    await tester.pumpAndSettle();
    final savedZoom = firstController.currentZoom;

    await tester.tap(find.text('other.pdf'));
    await _waitFor(tester, find.text('1 / 3'));
    expect(find.byType(PdfViewer), findsOneWidget);
    expect(access.openHandles.values, containsAll([other.path, file.path]));
    await tester.tap(find.text('view.pdf'));
    await _waitFor(tester, find.text('3 / 3'));
    expect(find.byType(PdfViewer), findsOneWidget);
    expect(activeController(), isNot(same(firstController)));
    expect(activeController().currentZoom, closeTo(savedZoom, 0.01));

    await tester.tap(find.byTooltip('ワークスペースの表示と操作'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('表示設定'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('システム'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('ダーク').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('ページ色を反転'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(PdfViewer))).brightness,
      Brightness.dark,
    );
    final display = await settings.loadDisplaySettings();
    expect(display.theme, AppTheme.dark);
    expect(display.invertPages, isTrue);
    await screenshot('viewer-dark');

    await tester.tap(find.byTooltip('全画面'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsNothing);
    await tester.tap(find.byTooltip('全画面を終了'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBar), findsOneWidget);
    final tab = find.ancestor(
      of: find.text('view.pdf'),
      matching: find.byType(InputChip),
    );
    await tester.tap(
      find.descendant(of: tab, matching: find.byTooltip('タブを閉じる')),
    );
    final closeDeadline = DateTime.now().add(const Duration(seconds: 8));
    while (access.openHandles.containsValue(file.path) &&
        DateTime.now().isBefore(closeDeadline)) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    expect(access.openHandles.containsValue(file.path), isFalse);
    expect((await history.readingPosition(docKey: key))?.page, 2);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
