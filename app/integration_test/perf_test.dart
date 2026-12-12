import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf_no_app/main.dart' as app;
import 'package:pdf_no_app/workspace/workspace_store.dart';
import 'package:pdfrx/pdfrx.dart';

import 'acceptance_support.dart';

const _pageCount = 300;
const _tabCount = 10;
const _frameBudgetMs = 1000 / 60;

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized()
    ..framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('measures startup, PDF rendering, scrolling and RSS', (
    tester,
  ) async {
    final startup = Stopwatch()..start();
    await bounded(app.main(), 'initialize the production app');
    final open = find.byKey(const Key('open-files')).hitTestable();
    expect(
      await _poll(tester, () async {
        return open.evaluate().length == 1 &&
            tester.widget<FilledButton>(open).onPressed != null;
      }),
      isTrue,
      reason: 'The home screen must be visible and ready to open PDFs',
    );
    startup.stop();

    final cache = await getTemporaryDirectory();
    final directory = await cache.createTemp('perf-pdf-');
    addTearDown(() => directory.delete(recursive: true));
    final paths = await bounded(
      _createFixtures(directory.path),
      'generate the synthetic PDFs',
    );
    final viewer = find.byType(PdfViewer);
    final firstPage = Stopwatch()..start();
    await _sendIncomingFiles(tester, paths.take(1));
    Duration? firstPaint;
    expect(
      await _poll(tester, () async {
        final sampleTime = firstPage.elapsed;
        if (!await _firstPageIsPainted(tester, viewer)) return false;
        firstPaint = sampleTime;
        return true;
      }),
      isTrue,
      reason: 'The first page marker must be visible in the composited viewer',
    );
    final controller = tester.widget<PdfViewer>(viewer).controller!;
    final firstDocument = tester
        .widget<PdfViewer>(viewer)
        .documentRef
        .resolveListenable();
    expect(controller.pageCount, _pageCount);
    final initialPage = controller.pageNumber!;
    final timings = <ui.FrameTiming>[];
    final collect = timings.addAll;
    await binding
        .watchPerformance(() async {
          binding.addTimingsCallback(collect);
          try {
            final bounds = tester.getRect(viewer);
            for (var swipe = 0; swipe < 5; swipe++) {
              await tester.timedDragFrom(
                bounds.center + Offset(0, bounds.height / 4),
                Offset(0, -bounds.height / 2),
                const Duration(milliseconds: 800),
              );
            }
            // Frame timings are sent in batches by the engine.
            await Future<void>.delayed(const Duration(seconds: 2));
          } finally {
            binding.removeTimingsCallback(collect);
          }
        }, reportKey: 'scroll_flutter')
        .timeout(const Duration(seconds: 30));
    final finalPage = controller.pageNumber!;
    expect(finalPage, greaterThan(initialPage));
    expect(timings.length, greaterThanOrEqualTo(30));
    final frameMs = [
      for (final timing in timings) _milliseconds(timing.totalSpan),
    ]..sort();
    double percentile(double p) => frameMs[(p * frameMs.length).ceil() - 1];

    await _sendIncomingFiles(tester, paths.skip(1));
    final support = await getApplicationSupportDirectory();
    final store = JsonWorkspaceStore(File('${support.path}/workspace.json'));
    expect(
      await pumpUntil(tester, 'all ten PDF tabs saved', () async {
        final snapshot = await store.load();
        final keys = snapshot?.workspace.allViews
            .map((view) => view.documentKey)
            .toList();
        if (keys == null || keys.length != _tabCount) return false;
        return paths.every((path) => keys.contains(File(path).uri.toString()));
      }),
      isTrue,
    );
    expect(
      await _poll(tester, () async {
        if (viewer.evaluate().length != 1) return false;
        final active = tester.widget<PdfViewer>(viewer).controller;
        return active != null &&
            active != controller &&
            active.isReady &&
            active.pageCount == _pageCount &&
            await _firstPageIsPainted(tester, viewer);
      }),
      isTrue,
      reason: 'The active viewer must render after all ten tabs open',
    );
    await Future<void>.delayed(const Duration(seconds: 2));
    final rss = ProcessInfo.currentRss;
    expect(rss, greaterThan(0));

    expect(
      await _poll(tester, () async {
        return find.byType(PdfViewer, skipOffstage: false).evaluate().length ==
                1 &&
            !controller.isReady &&
            firstDocument.document == null;
      }),
      isTrue,
      reason: 'Only the active viewer and its document should remain mounted',
    );
    final dormantRss = ProcessInfo.currentRss;
    expect(dormantRss, greaterThan(0));

    final report = <String, Object>{
      'build_mode': kProfileMode ? 'profile' : 'debug',
      'pdf_pages': _pageCount,
      'pdf_bytes': await File(paths.first).length(),
      'startup_to_home_ms': _milliseconds(startup.elapsed),
      'open_to_first_page_ms': _milliseconds(firstPaint!),
      'scroll_frames': frameMs.length,
      'scroll_start_page': initialPage,
      'scroll_end_page': finalPage,
      'scroll_avg_ms': frameMs.reduce((a, b) => a + b) / frameMs.length,
      'scroll_p90_ms': percentile(0.90),
      'scroll_p99_ms': percentile(0.99),
      'scroll_jank_budget_ms': _frameBudgetMs,
      'scroll_jank_fraction':
          frameMs.where((ms) => ms > _frameBudgetMs).length / frameMs.length,
      'open_tabs': _tabCount,
      'ten_tabs_rss_bytes': rss,
      'ten_tabs_dormant_rss_bytes': dormantRss,
    };
    binding.reportData ??= <String, dynamic>{};
    binding.reportData!['pdf_perf'] = report;
    // Native instrumentation and XCTest do not run a flutter drive callback.
    debugPrintSynchronously('PDF_PERF ${jsonEncode(report)}');
    await tester.pumpWidget(const SizedBox.shrink());
  }, timeout: const Timeout(Duration(minutes: 3)));
}

double _milliseconds(Duration duration) => duration.inMicroseconds / 1000;

Future<bool> _poll(WidgetTester tester, Future<bool> Function() ready) async {
  final timer = Stopwatch()..start();
  while (timer.elapsed < const Duration(seconds: 30)) {
    await tester.pump(const Duration(milliseconds: 16));
    if (await ready()) return true;
  }
  return false;
}

Future<void> _sendIncomingFiles(
  WidgetTester tester,
  Iterable<String> paths,
) async {
  final reply = await bounded(
    tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      'pdfnoapp/incoming',
      const StandardMethodCodec().encodeMethodCall(
        MethodCall('incoming', [
          for (final path in paths)
            {
              'documentKey': File(path).uri.toString(),
              'displayName': File(path).uri.pathSegments.last,
              'mimeType': 'application/pdf',
            },
        ]),
      ),
      null,
    ),
    'deliver synthetic files to the app',
  );
  expect(reply, isNotNull, reason: 'The app must handle incoming documents');
  const StandardMethodCodec().decodeEnvelope(reply!);
}

Future<bool> _firstPageIsPainted(WidgetTester tester, Finder viewer) async {
  if (viewer.evaluate().length != 1) return false;
  final rect = tester.getRect(viewer);
  if (rect.isEmpty) return false;
  final renderView = tester.binding.renderViews.single;
  // The profile XCTest build needs the real layer (debugLayer is debug-only).
  // ignore: invalid_use_of_protected_member
  final layer = renderView.layer! as OffsetLayer;
  final image = await layer.toImage(rect, pixelRatio: 0.125);
  try {
    final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
    for (var y = 0; y < image.height; y++) {
      var consecutive = 0;
      for (var x = 0; x < image.width; x++) {
        final offset = (y * image.width + x) * 4;
        final magenta =
            bytes.getUint8(offset) > 235 &&
            bytes.getUint8(offset + 1) < 25 &&
            bytes.getUint8(offset + 2) > 235;
        consecutive = magenta ? consecutive + 1 : 0;
        if (consecutive == 4) return true;
      }
    }
    return false;
  } finally {
    image.dispose();
  }
}

Future<List<String>> _createFixtures(String directory) =>
    Isolate.run(() => _writeFixtures(directory));

List<String> _writeFixtures(String directory) {
  const imageCount = 12;
  const imageSide = 256;
  const firstPageObject = 4 + imageCount;
  final kids = [
    for (var page = 0; page < _pageCount; page++)
      '${firstPageObject + page * 2} 0 R',
  ].join(' ');
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [$kids] /Count $_pageCount >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>',
  ];
  final random = math.Random(174);
  const hex = '0123456789abcdef';
  for (var image = 0; image < imageCount; image++) {
    final data = StringBuffer();
    for (var i = 0; i < imageSide * imageSide * 3; i++) {
      final byte = random.nextInt(256);
      data.write(hex[byte >> 4]);
      data.write(hex[byte & 15]);
    }
    data.write('>');
    objects.add(
      '<< /Type /XObject /Subtype /Image /Width $imageSide /Height $imageSide '
      '/ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode '
      '/Length ${data.length} >>\nstream\n$data\nendstream',
    );
  }
  for (var page = 0; page < _pageCount; page++) {
    final hasImage = page.isEven;
    final image = hasImage
        ? '/XObject << /Im ${4 + page ~/ 2 % imageCount} 0 R >>'
        : '';
    final content = StringBuffer()
      ..writeln('BT /F1 24 Tf 40 748 Td (Synthetic page ${page + 1}) Tj ET');
    if (hasImage) content.writeln('q 360 0 0 360 120 140 cm /Im Do Q');
    content.writeln('0.1 0.4 0.7 rg');
    for (var shape = 0; shape < 48; shape++) {
      content.writeln(
        '${40 + shape * 11} 580 6 ${20 + (shape * 9) % 100} re f',
      );
    }
    if (page == 0) content.writeln('1 0 1 rg 40 708 520 24 re f');
    final stream = firstPageObject + page * 2 + 1;
    objects.add(
      '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] '
      '/Resources << /Font << /F1 3 0 R >> $image >> /Contents $stream 0 R >>',
    );
    objects.add('<< /Length ${content.length} >>\nstream\n${content}endstream');
  }

  // All content is ASCII, so character offsets are also PDF byte offsets.
  final pdf = StringBuffer('%PDF-1.4\n');
  final xref = StringBuffer(
    'xref\n0 ${objects.length + 1}\n0000000000 65535 f \n',
  );
  for (var i = 0; i < objects.length; i++) {
    xref.writeln('${pdf.length.toString().padLeft(10, '0')} 00000 n ');
    pdf.writeln('${i + 1} 0 obj\n${objects[i]}\nendobj');
  }
  final xrefOffset = pdf.length;
  pdf
    ..write(xref)
    ..write(
      'trailer\n<< /Size ${objects.length + 1} /Root 1 0 R >>\n'
      'startxref\n$xrefOffset\n%%EOF\n',
    );
  final first = File('$directory/perf-01.pdf')
    ..writeAsStringSync(pdf.toString());
  return [
    first.path,
    for (var tab = 2; tab <= _tabCount; tab++)
      first
          .copySync('$directory/perf-${tab.toString().padLeft(2, '0')}.pdf')
          .path,
  ];
}
