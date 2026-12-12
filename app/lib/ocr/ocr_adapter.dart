import 'dart:math' as math;

import 'package:flutter/services.dart';

import '../annotations/annotation_geometry.dart';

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

  /// Corners in unrotated PDF user space, including the crop box offset.
  List<Offset> pdfCorners(PageGeometry page, Size imageSize) => [
    for (final corner in corners) _toPdfOffset(corner, page, imageSize),
  ];

  static Offset _toPdfOffset(Offset corner, PageGeometry page, Size imageSize) {
    final point = pdfPointFromLocal(corner, page, imageSize);
    return Offset(point.x, point.y);
  }

  Rect? get _bounds {
    if (corners.isEmpty) return null;
    final xs = corners.map((point) => point.dx);
    final ys = corners.map((point) => point.dy);
    return Rect.fromLTRB(
      xs.reduce(math.min),
      ys.reduce(math.min),
      xs.reduce(math.max),
      ys.reduce(math.max),
    );
  }
}

class OcrResult {
  OcrResult({required List<OcrBlock> blocks, this.imageSize})
    : blocks = List.unmodifiable(blocks);

  final List<OcrBlock> blocks;
  final Size? imageSize;

  Iterable<OcrBlock> get searchableBlocks => _orderedRows().expand(
    (row) => row.where(
      (block) =>
          block.direction != OcrWritingDirection.vertical &&
          block.corners.length == 4 &&
          block.corners.every((point) => point.isFinite) &&
          !(block._bounds?.isEmpty ?? true),
    ),
  );

  /// Groups fragments in the same horizontal row, then reads left to right.
  List<List<OcrBlock>> _orderedRows() {
    final positioned = <({OcrBlock block, Rect bounds, int index})>[];
    final unpositioned = <OcrBlock>[];
    for (final (index, block) in blocks.indexed) {
      if (block.text.trim().isEmpty) continue;
      final bounds = block._bounds;
      if (bounds == null) {
        unpositioned.add(block);
      } else {
        positioned.add((block: block, bounds: bounds, index: index));
      }
    }
    positioned.sort((a, b) {
      final vertical = a.bounds.center.dy.compareTo(b.bounds.center.dy);
      return vertical != 0 ? vertical : a.index.compareTo(b.index);
    });
    final rows = <List<OcrBlock>>[];
    var start = 0;
    while (start < positioned.length) {
      final anchor = positioned[start].bounds;
      var end = start + 1;
      while (end < positioned.length) {
        final next = positioned[end].bounds;
        final distance = next.center.dy - anchor.center.dy;
        if (distance > math.min(anchor.height, next.height) / 2) break;
        end++;
      }
      final row = positioned.sublist(start, end)
        ..sort((a, b) {
          final horizontal = a.bounds.left.compareTo(b.bounds.left);
          return horizontal != 0 ? horizontal : a.index.compareTo(b.index);
        });
      rows.add(row.map((part) => part.block).toList());
      start = end;
    }
    return [
      ...rows,
      for (final block in unpositioned) [block],
    ];
  }

  late final String text = _orderedRows()
      .map((row) => row.map((block) => block.text).join(' '))
      .join('\n');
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

  /// Recognizes a rendered PNG in memory.
  /// A [PlatformException] with [ocrModelDownloadRequired] prompts the user
  /// to download the model again.
  Future<OcrResult> recognize(Uint8List png);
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
  Future<OcrResult> recognize(Uint8List png) async {
    try {
      final response = await _channel.invokeMapMethod<String, Object?>(
        'recognize',
        png,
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
