// Renders every PDF of the render corpus with the app's PDF stack (PDFium with
// the app font fallback) and compares the result with Poppler/MuPDF reference
// ink (tool/fixtures/render_corpus). A page that opens but loses its text fails.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf_no_app/pdf/font_fallback.dart';
import 'package:pdfrx/pdfrx.dart';

import 'render_corpus_compare.dart';
import 'render_corpus_data.g.dart';

Future<RgbImage> _renderPage(
  String path,
  int pageNumber,
  int width,
  int height,
) async {
  for (var attempt = 0; attempt < 2; attempt++) {
    final document = await PdfDocument.openFile(
      path,
      useProgressiveLoading: false,
    );
    var newFonts = false;
    final fonts = document.associateFontManager(
      appPdfFontManager,
      onLoadComplete: (result) => newFonts |= result.hasLoadedFonts,
    );
    try {
      final page = document.pages[pageNumber - 1];
      final image = await page.render(
        width: width,
        height: height,
        fullWidth: width.toDouble(),
        fullHeight: height.toDouble(),
        backgroundColor: 0xffffffff,
      );
      if (image == null) throw StateError('render failed: $path p$pageNumber');
      // Let the missing-font event reach the association, then wait for loading.
      await Future<void>.delayed(Duration.zero);
      await fonts.waitForPendingLoads();
      try {
        // Like the viewer, reopen once when fonts were registered for this document.
        if (!newFonts || attempt == 1) {
          return RgbImage.fromBgra(image.pixels, image.width, image.height);
        }
      } finally {
        image.dispose();
      }
    } finally {
      fonts.dispose();
      await document.dispose();
    }
  }
  throw StateError('unreachable');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  final manifest = jsonDecode(
    utf8.decode(base64Decode(renderCorpusManifestBase64)),
  ) as Map<String, dynamic>;
  final defaults =
      manifest['recommended_comparator_defaults'] as Map<String, dynamic>;
  final threshold =
      (manifest['ink_metric'] as Map)['ink_delta_threshold'] as int;

  for (final fixture
      in (manifest['fixtures'] as List).cast<Map<String, dynamic>>()) {
    final id = fixture['id'] as String;
    final data = renderCorpusPdfsBase64[id];
    if (data == null) {
      continue; // fixtures too large to bundle (see manifest commit_eligible)
    }
    testWidgets('render corpus: $id', (tester) async {
      await pdfrxFlutterInitialize();
      final dir = await Directory.systemTemp.createTemp('render-corpus-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/$id.pdf');
      await file.writeAsBytes(base64Decode(data));
      for (final page
          in (fixture['pages'] as List).cast<Map<String, dynamic>>()) {
        final number = page['page_number'] as int;
        final watch = Stopwatch()..start();
        final image = await tester.runAsync(
          () => _renderPage(
            file.path,
            number,
            page['ref_width_px'] as int,
            page['ref_height_px'] as int,
          ),
        );
        watch.stop();
        final failures = compareWithReference(
          image!,
          page,
          defaults,
          threshold: threshold,
        );
        // Timing and RSS go to the log for the fallback cost report (#262).
        // ignore: avoid_print
        print(
          '[render-corpus] $id p$number ${watch.elapsedMilliseconds}ms '
          'rss=${ProcessInfo.currentRss ~/ (1024 * 1024)}MB failures=${failures.length}',
        );
        expect(
          failures,
          isEmpty,
          reason:
              '$id page $number differs from the reference:\n${failures.take(20).join('\n')}',
        );
      }
    });
  }
}
