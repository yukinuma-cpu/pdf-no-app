import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf_no_app/ocr/ocr_adapter.dart';

const _enabled = bool.fromEnvironment('OCR_POC');
const _expectUnavailable = bool.fromEnvironment('OCR_EXPECT_UNAVAILABLE');
const _baseline = bool.fromEnvironment('OCR_BASELINE');
const _width = 1200;
const _height = 240;

const _fixtures = [
  (
    id: 'regular',
    text: '日本語の文字認識を確認します。',
    family: 'sans-serif',
    weight: FontWeight.normal,
    size: 54.0,
  ),
  (
    id: 'bold',
    text: '東京駅で新幹線に乗ります。',
    family: 'serif',
    weight: FontWeight.bold,
    size: 66.0,
  ),
  (
    id: 'small',
    text: 'これは画像から読み取る練習です。',
    family: 'monospace',
    weight: FontWeight.normal,
    size: 36.0,
  ),
];

Future<void> _writeImage(
  File file, {
  required String text,
  required String family,
  required FontWeight weight,
  required double size,
}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
  final painter = TextPainter(
    text: TextSpan(
      text: text,
      style: TextStyle(
        color: Colors.black,
        fontFamily: family,
        fontWeight: weight,
        fontSize: size,
      ),
    ),
    locale: const Locale('ja', 'JP'),
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: _width - 96);
  try {
    painter.paint(canvas, const Offset(48, 48));
  } finally {
    painter.dispose();
  }
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(_width, _height);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      await file.writeAsBytes(
        png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes),
      );
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const adapter = PlatformOcrAdapter();

  testWidgets('iOS 15 hides the OCR action and shows the reason', (
    tester,
  ) async {
    final available = await adapter.isAvailable();
    expect(available, isFalse);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: available
              ? FilledButton(
                  onPressed: () => fail('OCR action must be hidden on iOS 15'),
                  child: const Text('日本語 OCR'),
                )
              : const Text(iosJapaneseOcrUnavailable),
        ),
      ),
    );
    expect(find.byType(FilledButton), findsNothing);
    expect(find.text(iosJapaneseOcrUnavailable), findsOneWidget);
    await expectLater(
      adapter.recognize('/unused.png'),
      throwsA(
        isA<PlatformException>()
            .having((e) => e.code, 'code', 'unavailable')
            .having((e) => e.message, 'message', iosJapaneseOcrUnavailable),
      ),
    );
  }, skip: !_enabled || !_expectUnavailable || _baseline);

  for (final fixture in _fixtures) {
    testWidgets('Japanese OCR: ${fixture.id}', (tester) async {
      expect(await adapter.isAvailable(), isTrue);
      final dir = await Directory.systemTemp.createTemp('ocr-poc-');
      try {
        final image = File('${dir.path}/sample.png');
        await _writeImage(
          image,
          text: fixture.text,
          family: fixture.family,
          weight: fixture.weight,
          size: fixture.size,
        );
        final imageBytes = await image.length();
        final result = await adapter.recognize(image.path);
        final actual = result.blocks.map((block) => block.text).join('\n');
        final record = jsonEncode({
          'id': fixture.id,
          'expected': fixture.text,
          'actual': actual,
          'imageBytes': imageBytes,
          'imageWidth': _width,
          'imageHeight': _height,
          'rawRgbaBytes': _width * _height * 4,
          'expectedUtf8Bytes': utf8.encode(fixture.text).length,
          'actualUtf8Bytes': utf8.encode(actual).length,
        });
        // The CI reporter computes raw and NFKC-normalized CER from this record.
        // ignore: avoid_print
        print('OCR_POC_SAMPLE ${base64Encode(utf8.encode(record))}');
        expect(result.blocks, isNotEmpty);
        for (final block in result.blocks) {
          expect(block.confidence, inInclusiveRange(0.0, 1.0));
          expect(block.corners, hasLength(4));
          for (final point in block.corners) {
            expect(point.dx, inInclusiveRange(0, _width));
            expect(point.dy, inInclusiveRange(0, _height));
          }
        }
      } finally {
        await dir.delete(recursive: true);
      }
    }, skip: !_enabled || _expectUnavailable || _baseline);

    testWidgets('Japanese OCR baseline (ML Kit disabled): ${fixture.id}', (
      tester,
    ) async {
      expect(await adapter.isAvailable(), isFalse);
      final dir = await Directory.systemTemp.createTemp('ocr-poc-baseline-');
      try {
        final image = File('${dir.path}/sample.png');
        await _writeImage(
          image,
          text: fixture.text,
          family: fixture.family,
          weight: fixture.weight,
          size: fixture.size,
        );
        final imageBytes = await image.length();
        await expectLater(
          adapter.recognize(image.path),
          throwsA(
            isA<PlatformException>().having(
              (e) => e.code,
              'code',
              'unavailable',
            ),
          ),
        );
        final record = jsonEncode({
          'id': fixture.id,
          'expected': fixture.text,
          'imageBytes': imageBytes,
          'imageWidth': _width,
          'imageHeight': _height,
          'rawRgbaBytes': _width * _height * 4,
          'expectedUtf8Bytes': utf8.encode(fixture.text).length,
        });
        // ignore: avoid_print
        print('OCR_POC_BASELINE_SAMPLE ${base64Encode(utf8.encode(record))}');
      } finally {
        await dir.delete(recursive: true);
      }
    }, skip: !_enabled || !_baseline);
  }
}
