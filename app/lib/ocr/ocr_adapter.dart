import 'dart:ui';

import 'package:flutter/services.dart';

const iosJapaneseOcrUnavailable = '日本語 OCR を使うには iOS 16 以降が必要です。';

enum OcrWritingDirection { horizontal, vertical, unknown }

class OcrBlock {
  OcrBlock({
    required this.text,
    required List<Offset> corners,
    required this.confidence,
    required this.direction,
  }) : corners = List.unmodifiable(corners);

  final String text;

  /// Clockwise from the top left, in stored image pixels. The origin is at the
  /// top left, x increases rightward, and y increases downward.
  final List<Offset> corners;
  final double confidence;
  final OcrWritingDirection direction;
}

class OcrResult {
  OcrResult({required List<OcrBlock> blocks})
    : blocks = List.unmodifiable(blocks);

  final List<OcrBlock> blocks;
}

abstract interface class OcrAdapter {
  Future<bool> isAvailable();

  /// Reads an app-local image path. The caller keeps the file until completion.
  Future<OcrResult> recognize(String imagePath);
}

class PlatformOcrAdapter implements OcrAdapter {
  const PlatformOcrAdapter();

  static const _channel = MethodChannel('pdfnoapp/ocr');

  @override
  Future<bool> isAvailable() async {
    try {
      return await _channel.invokeMethod<bool>('isAvailable') ?? false;
    } on MissingPluginException {
      return false;
    }
  }

  @override
  Future<OcrResult> recognize(String imagePath) async {
    try {
      final response = await _channel.invokeMapMethod<String, Object?>(
        'recognize',
        {'imagePath': imagePath},
      );
      final blocks = (response!['blocks'] as List).cast<Map>();
      return OcrResult(
        blocks: [
          for (final block in blocks)
            OcrBlock(
              text: block['text'] as String,
              corners: [
                for (final point in (block['corners'] as List).cast<List>())
                  Offset(
                    (point[0] as num).toDouble(),
                    (point[1] as num).toDouble(),
                  ),
              ],
              confidence: (block['confidence'] as num).toDouble(),
              direction: switch (block['direction']) {
                'horizontal' => OcrWritingDirection.horizontal,
                'vertical' => OcrWritingDirection.vertical,
                _ => OcrWritingDirection.unknown,
              },
            ),
        ],
      );
    } on MissingPluginException {
      throw PlatformException(code: 'unavailable', message: 'OCR を利用できません。');
    }
  }
}
