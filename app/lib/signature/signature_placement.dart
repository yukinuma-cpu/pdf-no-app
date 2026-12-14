import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../annotations/annotation_geometry.dart';
import '../src/rust/api/annotation_api.dart';
import 'signature.dart';

// Both descriptions identify existing signature annotations regardless of UI locale.
const signatureContents = '手書き署名';

bool isSignatureContents(String? contents) =>
    contents == signatureContents || contents == 'Handwritten signature';

/// Placement coordinates are in the displayed (rotated) page's points.
class SignaturePlacement {
  SignaturePlacement(this.signature);

  final HandwrittenSignature signature;

  late final _paths = [
    for (final stroke in signature.strokes)
      Path()..addPolygon([
        for (final point in stroke)
          Offset(point.x, point.y / signature.aspectRatio),
      ], false),
  ];

  Size _extent(double width) => Size(width, width / signature.aspectRatio);

  Rect initiallyAt(Offset point, Size page) {
    final width = math.min(
      144.0,
      math.min(page.width, page.height * signature.aspectRatio),
    );
    final rect = Rect.fromCenter(
      center: point,
      width: width,
      height: _extent(width).height,
    );
    return move(rect, Offset.zero, page);
  }

  Rect move(Rect rect, Offset delta, Size page) {
    final shifted = rect.shift(delta);
    return Offset(
          shifted.left
              .clamp(0.0, math.max(0.0, page.width - rect.width))
              .toDouble(),
          shifted.top
              .clamp(0.0, math.max(0.0, page.height - rect.height))
              .toDouble(),
        ) &
        rect.size;
  }

  static List<Offset> corners(Rect rect) => [
    rect.topLeft,
    rect.topRight,
    rect.bottomRight,
    rect.bottomLeft,
  ];

  Rect resize(Rect original, int handle, Offset delta, Size page) {
    final corners = SignaturePlacement.corners(original);
    final anchor = corners[(handle + 2) % 4];
    final diagonal = corners[handle] - anchor;
    final proposed = diagonal + delta;
    final scale =
        (proposed.dx * diagonal.dx + proposed.dy * diagonal.dy) /
        diagonal.distanceSquared;
    final availableWidth = diagonal.dx > 0 ? page.width - anchor.dx : anchor.dx;
    final availableHeight = diagonal.dy > 0
        ? page.height - anchor.dy
        : anchor.dy;
    final maxScale = math.max(
      1.0,
      math.min(
        availableWidth / original.width,
        availableHeight / original.height,
      ),
    );
    final minScale = math.min(maxScale, 12 / original.longestSide);
    return Rect.fromPoints(
      anchor,
      anchor + diagonal * scale.clamp(minScale, maxScale).toDouble(),
    );
  }

  double _width(Rect rect) =>
      math.max(0.5, rect.width * signature.widthFactor / 72);

  void paint(Canvas canvas, Rect rect, double displayScale, double zoom) {
    final display = Rect.fromLTRB(
      rect.left * displayScale,
      rect.top * displayScale,
      rect.right * displayScale,
      rect.bottom * displayScale,
    );
    canvas.save();
    canvas.translate(display.left, display.top);
    canvas.scale(display.width);
    final width = _width(rect) / rect.width;
    final color = signature.color.color;
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = width
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    for (final (index, stroke) in signature.strokes.indexed) {
      if (stroke.length == 1) {
        canvas.drawCircle(
          Offset(stroke.first.x, stroke.first.y / signature.aspectRatio),
          width / 2,
          Paint()..color = color,
        );
      } else {
        canvas.drawPath(_paths[index], paint);
      }
    }
    canvas.restore();

    final frame = Paint()..color = const Color(0xff1769aa);
    final handleRadius = 5 / zoom;
    canvas.drawRect(
      display,
      frame
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1 / zoom,
    );
    frame.style = PaintingStyle.fill;
    for (final corner in corners(display)) {
      canvas.drawCircle(corner, handleRadius, frame);
      canvas.drawCircle(
        corner,
        handleRadius * 0.55,
        Paint()..color = Colors.white,
      );
    }
  }

  AnnotationDto toAnnotation(
    Rect rect,
    PageGeometry geometry,
    int page, {
    String contents = signatureContents,
  }) {
    final size = geometry.displaySize;
    final width = _width(rect);
    final bounds = rect.inflate(width / 2);
    final color = signature.color.color;
    return AnnotationDto(
      id: '',
      page: page,
      rect: pdfRectBetween(
        pdfPointFromLocal(bounds.topLeft, geometry, size),
        pdfPointFromLocal(bounds.bottomRight, geometry, size),
      ),
      color: ColorDto(r: color.r, g: color.g, b: color.b),
      opacity: 1,
      author: '',
      contents: contents,
      subtype: AnnotationSubtype.ink,
      quadPoints: const [],
      strokes: [
        for (final stroke in signature.strokes)
          [
            for (final point in stroke)
              pdfPointFromLocal(
                Offset(
                  rect.left + point.x * rect.width,
                  rect.top + point.y * rect.height,
                ),
                geometry,
                size,
              ),
          ],
      ],
      borderWidth: width,
      fontSize: 0,
    );
  }
}
