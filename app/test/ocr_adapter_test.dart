import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/annotations/annotation_geometry.dart';
import 'package:pdf_no_app/ocr/ocr_adapter.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pdfnoapp/ocr');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'channel forwards the PNG bytes and decodes a fake channel result',
    () async {
      final points = [
        const Offset(10, 20),
        const Offset(50, 21),
        const Offset(50, 40),
        const Offset(10, 39),
      ];
      final png = Uint8List.fromList([137, 80, 78, 71]);
      final fakeResult = OcrResult(
        blocks: [
          OcrBlock(
            text: '日本語',
            corners: points,
            confidence: 0.875,
            direction: OcrWritingDirection.horizontal,
          ),
        ],
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'availability') return {'state': 'ready'};
        expect(call.method, 'recognize');
        expect(call.arguments, png);
        return {
          'blocks': [
            for (final block in fakeResult.blocks)
              {
                'text': block.text,
                'corners': [
                  for (final point in block.corners)
                    [point.dx, point.dy.toInt()],
                ],
                'confidence': block.confidence,
                'direction': block.direction.name,
              },
          ],
        };
      });
      const adapter = PlatformOcrAdapter();
      expect((await adapter.availability()).state, OcrState.ready);
      expect(await adapter.isAvailable(), isTrue);
      expect((await adapter.ensureModel().single).state, OcrState.ready);
      final block = (await adapter.recognize(png)).blocks.single;
      expect(block.text, '日本語');
      expect(block.corners, points);
      expect(block.confidence, 0.875);
      expect(block.direction, OcrWritingDirection.horizontal);
    },
  );

  test('unregistered OCR is unavailable', () async {
    const adapter = PlatformOcrAdapter();
    expect(
      (await adapter.availability()).reason,
      OcrUnavailableReason.disabled,
    );
    await expectLater(
      adapter.recognize(Uint8List(1)),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'unavailable'),
      ),
    );
  });

  test('availability checks do not request the model', () async {
    const modelControl = MethodChannel('pdfnoapp/ocr/model');
    final invoked = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      invoked.add(call.method);
      return {'state': 'notDownloaded'};
    });
    messenger.setMockMethodCallHandler(modelControl, (call) async {
      invoked.add(call.method);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(modelControl, null));
    const adapter = PlatformOcrAdapter();
    expect((await adapter.availability()).state, OcrState.notDownloaded);
    expect(await adapter.isAvailable(), isFalse);
    expect(invoked, ['availability', 'availability']);
  });

  test('recognition text follows rows and preserves text without corners', () {
    OcrBlock line(String text, double x, double y) => OcrBlock(
      text: text,
      corners: [Offset(x, y), Offset(x + 10, y + 10)],
      confidence: 1,
      direction: OcrWritingDirection.unknown,
    );
    final result = OcrResult(
      blocks: [
        line('next', 0, 25),
        line('right', 30, 0),
        line('left', 0, 3),
        OcrBlock(
          text: 'no bounds',
          corners: [],
          confidence: 1,
          direction: OcrWritingDirection.unknown,
        ),
      ],
    );
    expect(result.text, 'left right\nnext\nno bounds');
  });

  test('image coordinates map through crop offsets and page rotation', () {
    final line = OcrBlock(
      text: 'A',
      corners: [const Offset(20, 40)],
      confidence: 1,
      direction: OcrWritingDirection.horizontal,
    );
    const crop = RectDto(x1: 10, y1: 20, x2: 110, y2: 220);
    const expected = {
      0: Offset(30, 180),
      90: Offset(30, 60),
      180: Offset(90, 60),
      270: Offset(90, 180),
    };
    for (final entry in expected.entries) {
      expect(
        line
            .pdfCorners(
              PageGeometry(cropBox: crop, rotation: entry.key),
              const Size(100, 200),
            )
            .single,
        entry.value,
      );
    }
  });
}
