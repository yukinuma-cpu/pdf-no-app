import 'package:flutter/services.dart';

const iosJapaneseOcrUnavailable = '日本語 OCR を使うには iOS 16 以降が必要です。';

/// PlatformException code returned when OCR needs a new model download.
const ocrModelDownloadRequired = 'model_download_required';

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

enum OcrState { ready, notDownloaded, downloading, unavailable }

enum OcrUnavailableReason {
  noPlayServices,
  unsupportedOs,
  disabled,
  offline,
  downloadFailed,
}

class OcrAvailability {
  const OcrAvailability(
    this.state, {
    this.reason,
    this.bytesDownloaded,
    this.totalBytes,
    this.errorCode,
  });

  factory OcrAvailability._fromMap(Map<Object?, Object?> map) {
    final reason = map['reason'] as String?;
    return OcrAvailability(
      OcrState.values.byName(map['state'] as String),
      reason: reason == null
          ? null
          : OcrUnavailableReason.values.byName(reason),
      bytesDownloaded: map['bytesDownloaded'] as int?,
      totalBytes: map['totalBytes'] as int?,
      errorCode: map['errorCode'] as int?,
    );
  }

  final OcrState state;
  final OcrUnavailableReason? reason;
  final int? bytesDownloaded;
  final int? totalBytes;
  final int? errorCode;

  double? get progress {
    final total = totalBytes;
    final downloaded = bytesDownloaded;
    if (total == null || total <= 0 || downloaded == null) {
      return null;
    }
    return (downloaded / total).clamp(0.0, 1.0).toDouble();
  }
}

abstract interface class OcrAdapter {
  Future<bool> isAvailable();

  Future<OcrAvailability> availability();

  /// Starts Android model setup in response to the user's Download action.
  /// Cancelling the subscription requests best-effort cancellation on Android.
  Stream<OcrAvailability> ensureModel();

  /// Reads an app-local image path. The caller keeps the file until completion.
  /// A [PlatformException] with [ocrModelDownloadRequired] prompts the user
  /// to download the model again.
  Future<OcrResult> recognize(String imagePath);
}

class PlatformOcrAdapter implements OcrAdapter {
  const PlatformOcrAdapter();

  static const _channel = MethodChannel('pdfnoapp/ocr');

  static const _model = EventChannel('pdfnoapp/ocr/model');
  static bool _requestInProgress = false;

  @override
  Future<OcrAvailability> availability() async {
    try {
      final response = await _channel.invokeMapMethod<Object?, Object?>(
        'availability',
      );
      return OcrAvailability._fromMap(response!);
    } on MissingPluginException {
      return const OcrAvailability(
        OcrState.unavailable,
        reason: OcrUnavailableReason.disabled,
      );
    }
  }

  @override
  Future<bool> isAvailable() async =>
      (await availability()).state == OcrState.ready;

  @override
  Stream<OcrAvailability> ensureModel() async* {
    if (_requestInProgress) {
      yield await availability();
      return;
    }
    _requestInProgress = true;
    try {
      final current = await availability();
      if (current.state != OcrState.notDownloaded) {
        yield current;
        return;
      }
      yield* _model.receiveBroadcastStream().map(
        (event) => OcrAvailability._fromMap(event as Map<Object?, Object?>),
      );
    } finally {
      _requestInProgress = false;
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
