import 'dart:ui';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/ocr/ocr_adapter.dart';

class FakeOcrAdapter implements OcrAdapter {
  const FakeOcrAdapter({required this.available, required this.result});

  final bool available;
  final OcrResult result;

  @override
  Future<bool> isAvailable() async => available;

  @override
  Future<OcrAvailability> availability() async =>
      OcrAvailability(available ? OcrState.ready : OcrState.unavailable);

  @override
  Stream<OcrAvailability> ensureModel() async* {
    yield await availability();
  }

  @override
  Future<OcrResult> recognize(String imagePath) async {
    if (!available) {
      throw PlatformException(code: 'unavailable');
    }
    if (imagePath != '/cache/sample.png') {
      throw PlatformException(code: 'invalid_image');
    }
    return result;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('pdfnoapp/ocr');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'channel forwards the image path and decodes a fake adapter result',
    () async {
      final points = [
        const Offset(10, 20),
        const Offset(50, 21),
        const Offset(50, 40),
        const Offset(10, 39),
      ];
      final fake = FakeOcrAdapter(
        available: true,
        result: OcrResult(
          blocks: [
            OcrBlock(
              text: '日本語',
              corners: points,
              confidence: 0.875,
              direction: OcrWritingDirection.horizontal,
            ),
          ],
        ),
      );
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'availability') {
          return {'state': (await fake.availability()).state.name};
        }
        expect(call.method, 'recognize');
        final result = await fake.recognize(
          call.arguments['imagePath'] as String,
        );
        return {
          'blocks': [
            for (final block in result.blocks)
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
      final block = (await adapter.recognize('/cache/sample.png'))
          .blocks
          .single;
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
      adapter.recognize('/cache/sample.png'),
      throwsA(
        isA<PlatformException>().having((e) => e.code, 'code', 'unavailable'),
      ),
    );
  });
}
