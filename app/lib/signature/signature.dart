import '../l10n/app_localizations.dart';

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

enum SignatureColor {
  black(Color(0xff000000)),
  navy(Color(0xff182951)),
  red(Color(0xffb42328));

  const SignatureColor(this.color);

  String label(AppLocalizations l10n) => switch (this) {
    black => l10n.black,
    navy => l10n.navy,
    red => l10n.red,
  };
  final Color color;
}

class SignaturePoint {
  const SignaturePoint(this.x, this.y, this.pressure);

  final double x;
  final double y;
  final double pressure;

  double get widthFactor => 0.5 + pressure;

  List<double> toJson() => [x, y, pressure];

  static SignaturePoint fromJson(Object? json) {
    if (json is! List || json.length != 3) throw const FormatException();
    double component(int index) {
      final value = json[index];
      if (value is! num || !value.isFinite || value < 0 || value > 1) {
        throw const FormatException();
      }
      return value.toDouble();
    }

    return SignaturePoint(component(0), component(1), component(2));
  }
}

class HandwrittenSignature {
  HandwrittenSignature({
    required this.color,
    required this.aspectRatio,
    required List<List<SignaturePoint>> strokes,
  }) : strokes = List.unmodifiable(
         strokes.map(List<SignaturePoint>.unmodifiable),
       ),
       widthFactor = _meanWidth(strokes) {
    validate(aspectRatio, this.strokes);
  }

  static const maxStrokePoints = 5000;
  static const maxPoints = 50000;

  final SignatureColor color;
  final double aspectRatio;
  final List<List<SignaturePoint>> strokes;
  final double widthFactor;

  static void validate(double aspectRatio, List<List<SignaturePoint>> strokes) {
    if (!aspectRatio.isFinite || aspectRatio < 0.001 || aspectRatio > 1000) {
      throw ArgumentError.value(aspectRatio, 'aspectRatio');
    }
    if (strokes.isEmpty) throw ArgumentError('Signature has no strokes');
    var count = 0;
    for (final stroke in strokes) {
      count += stroke.length;
      if (stroke.isEmpty ||
          stroke.length > maxStrokePoints ||
          count > maxPoints) {
        throw ArgumentError('Invalid number of signature points');
      }
      for (final point in stroke) {
        if (!_normalized(point.x) ||
            !_normalized(point.y) ||
            !_normalized(point.pressure)) {
          throw ArgumentError(
            'Signature components must be finite and in [0, 1]',
          );
        }
      }
    }
  }

  static bool _normalized(double value) =>
      value.isFinite && value >= 0 && value <= 1;

  static double _meanWidth(List<List<SignaturePoint>> strokes) {
    var total = 0.0;
    var count = 0;
    for (final stroke in strokes) {
      for (final point in stroke) {
        total += point.widthFactor;
        count++;
      }
    }
    return total / count;
  }

  factory HandwrittenSignature.fromPad(
    SignatureColor color,
    Size pad,
    List<List<SignaturePoint>> strokes,
  ) {
    var left = pad.width;
    var right = 0.0;
    var top = pad.height;
    var bottom = 0.0;
    for (final stroke in strokes) {
      for (final point in stroke) {
        left = math.min(left, point.x);
        right = math.max(right, point.x);
        top = math.min(top, point.y);
        bottom = math.max(bottom, point.y);
      }
    }
    final width = math.max(right - left + 8, 12.0);
    final height = math.max(bottom - top + 8, 12.0);
    final origin = Offset(
      (left + right - width) / 2,
      (top + bottom - height) / 2,
    );
    return HandwrittenSignature(
      color: color,
      aspectRatio: width / height,
      strokes: [
        for (final stroke in strokes)
          [
            for (final point in stroke)
              SignaturePoint(
                (point.x - origin.dx) / width,
                (point.y - origin.dy) / height,
                point.pressure,
              ),
          ],
      ],
    );
  }

  Map<String, Object> toJson() => {
    'color': color.name,
    'aspectRatio': aspectRatio,
    'strokes': [
      for (final stroke in strokes)
        [for (final point in stroke) point.toJson()],
    ],
  };

  factory HandwrittenSignature.fromJson(Object? json) {
    if (json is! Map) throw const FormatException();
    final ratio = json['aspectRatio'];
    final raw = json['strokes'];
    if (ratio is! num ||
        !ratio.isFinite ||
        ratio < 0.001 ||
        ratio > 1000 ||
        raw is! List ||
        raw.isEmpty) {
      throw const FormatException();
    }
    var count = 0;
    final strokes = <List<SignaturePoint>>[];
    for (final stroke in raw) {
      if (stroke is! List ||
          stroke.isEmpty ||
          stroke.length > maxStrokePoints) {
        throw const FormatException();
      }
      count += stroke.length;
      if (count > maxPoints) throw const FormatException();
      strokes.add(stroke.map(SignaturePoint.fromJson).toList());
    }
    return HandwrittenSignature(
      color: SignatureColor.values.byName(json['color'] as String),
      aspectRatio: ratio.toDouble(),
      strokes: strokes,
    );
  }
}

/// Paint a stored signature in a fitted rectangle.
void paintSignature(
  Canvas canvas,
  Rect rect,
  HandwrittenSignature signature, {
  required double width,
  bool pressure = false,
}) {
  if (rect.isEmpty) return;
  paintSignatureStrokes(
    canvas,
    signature.strokes,
    signature.color.color,
    width,
    (point) => Offset(
      rect.left + point.x * rect.width,
      rect.top + point.y * rect.height,
    ),
    pressure: pressure,
  );
}

void paintSignatureStrokes(
  Canvas canvas,
  List<List<SignaturePoint>> strokes,
  Color color,
  double width,
  Offset Function(SignaturePoint) offset, {
  required bool pressure,
}) {
  final paint = Paint()
    ..color = color
    ..strokeWidth = width
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..style = PaintingStyle.stroke;
  for (final stroke in strokes) {
    if (stroke.isEmpty) continue;
    var previous = stroke.first;
    var start = offset(previous);
    if (stroke.length == 1) {
      canvas.drawCircle(
        start,
        width * (pressure ? previous.widthFactor : 1) / 2,
        Paint()..color = color,
      );
    } else if (pressure) {
      for (final point in stroke.skip(1)) {
        final end = offset(point);
        paint.strokeWidth =
            width * (previous.widthFactor + point.widthFactor) / 2;
        canvas.drawLine(start, end, paint);
        start = end;
        previous = point;
      }
    } else {
      final path = Path()..moveTo(start.dx, start.dy);
      for (final point in stroke.skip(1)) {
        final end = offset(point);
        path.lineTo(end.dx, end.dy);
      }
      canvas.drawPath(path, paint);
    }
  }
}
