import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../src/rust/api/annotation_api.dart';
import 'annotation_geometry.dart';

enum ShapeTool {
  square('四角形', AnnotationSubtype.square),
  circle('楕円', AnnotationSubtype.circle),
  line('直線', AnnotationSubtype.line),
  arrow('矢印', AnnotationSubtype.line);

  const ShapeTool(this.label, this.subtype);

  final String label;
  final AnnotationSubtype subtype;

  AnnotationDto? annotation({
    required int page,
    required PointDto start,
    required PointDto end,
    required ColorDto color,
    required double opacity,
    required double width,
  }) {
    final bounds = pdfRectBetween(start, end);
    final isLine = subtype == AnnotationSubtype.line;
    if (isLine
        ? start == end
        : bounds.x1 == bounds.x2 || bounds.y1 == bounds.y2) {
      return null;
    }
    final margin = this == arrow
        ? math.max(width * 4.5, 8.0)
        : math.max(width, 1.0);
    return AnnotationDto(
      id: '',
      page: page,
      rect: isLine
          ? RectDto(
              x1: bounds.x1 - margin,
              y1: bounds.y1 - margin,
              x2: bounds.x2 + margin,
              y2: bounds.y2 + margin,
            )
          : bounds,
      color: color,
      opacity: opacity,
      subtype: subtype,
      quadPoints: const [],
      strokes: const [],
      borderWidth: width,
      fontSize: 0,
      lineStart: isLine ? start : null,
      lineEnd: isLine ? end : null,
      lineEndEnding: this == arrow ? 'OpenArrow' : null,
    );
  }
}

enum StampTool {
  confirmed('確認済'),
  approved('承認'),
  done('済'),
  important('重要'),
  draft('下書き');

  const StampTool(this.label);

  final String label;

  AnnotationDto annotation(int page, PointDto point, PageGeometry geometry) =>
      AnnotationDto(
        id: '',
        page: page,
        rect: anchoredAnnotationRect(
          point,
          geometry,
          geometry.rotation == 90 || geometry.rotation == 270
              ? const Size(32, 96)
              : const Size(96, 32),
        ),
        color: const ColorDto(r: .9, g: .15, b: .15),
        opacity: 1,
        subtype: AnnotationSubtype.stamp,
        quadPoints: const [],
        strokes: const [],
        borderWidth: 0,
        fontSize: 0,
        stampPreset: label,
      );
}

extension ShapeAnnotation on AnnotationDto {
  bool get isShapeOrStamp => switch (subtype) {
    AnnotationSubtype.square ||
    AnnotationSubtype.circle ||
    AnnotationSubtype.line ||
    AnnotationSubtype.stamp => true,
    _ => false,
  };

  AnnotationDto translated(PointDto from, PointDto to, RectDto page) {
    // Allow lines whose padded appearance bounds already cross a page edge.
    final dx = (to.x - from.x).clamp(
      math.min(0.0, page.x1 - rect.x1),
      math.max(0.0, page.x2 - rect.x2),
    );
    final dy = (to.y - from.y).clamp(
      math.min(0.0, page.y1 - rect.y1),
      math.max(0.0, page.y2 - rect.y2),
    );
    PointDto? translate(PointDto? point) =>
        point == null ? null : PointDto(x: point.x + dx, y: point.y + dy);
    return AnnotationDto(
      id: id,
      page: this.page,
      rect: RectDto(
        x1: rect.x1 + dx,
        y1: rect.y1 + dy,
        x2: rect.x2 + dx,
        y2: rect.y2 + dy,
      ),
      color: color,
      opacity: opacity,
      author: author,
      contents: contents,
      subtype: subtype,
      quadPoints: quadPoints,
      strokes: strokes,
      borderWidth: borderWidth,
      fontSize: fontSize,
      interiorColor: interiorColor,
      lineStart: translate(lineStart),
      lineEnd: translate(lineEnd),
      lineStartEnding: lineStartEnding,
      lineEndEnding: lineEndEnding,
      stampPreset: stampPreset,
    );
  }

  void paintShape(Canvas canvas, PageGeometry geometry, Size display) {
    final scale = display.width / geometry.displaySize.width;
    final bounds = localFromPdfRect(rect, geometry, display);
    Color paintColor(ColorDto? rgb) => Color.from(
      alpha: opacity,
      red: rgb?.r ?? 0,
      green: rgb?.g ?? 0,
      blue: rgb?.b ?? 0,
    );
    final stroke = Paint()
      ..color = paintColor(color)
      ..style = PaintingStyle.stroke
      ..strokeWidth = borderWidth * scale;
    final fill = interiorColor;
    switch (subtype) {
      case AnnotationSubtype.square:
      case AnnotationSubtype.circle:
        final width = math.min(stroke.strokeWidth, bounds.shortestSide);
        final outline = bounds.deflate(width / 2);
        final draw = subtype == AnnotationSubtype.square
            ? canvas.drawRect
            : canvas.drawOval;
        if (fill != null) {
          draw(outline, Paint()..color = paintColor(fill));
        }
        if (width > 0) {
          stroke.strokeWidth = width;
          draw(outline, stroke);
        }
      case AnnotationSubtype.line:
        final start = lineStart;
        final end = lineEnd;
        if (start == null || end == null) return;
        final a = localFromPdfPoint(start, geometry, display);
        final b = localFromPdfPoint(end, geometry, display);
        final direction = b - a;
        if (direction == Offset.zero) return;
        canvas.drawLine(a, b, stroke);
        final unit = direction / direction.distance;
        void ending(Offset tip, Offset outward, String? name) {
          final size = math.max(borderWidth * 4.0, 7.0) * scale;
          final normal = Offset(-outward.dy, outward.dx);
          final path = Path();
          switch (name) {
            case 'OpenArrow':
            case 'ClosedArrow':
            case 'ROpenArrow':
            case 'RClosedArrow':
              final reverse = name == 'ROpenArrow' || name == 'RClosedArrow';
              final base =
                  tip -
                  outward * (size * math.sqrt(3) / 2 * (reverse ? -1 : 1));
              final left = base + normal * (size / 2);
              final right = base - normal * (size / 2);
              path
                ..moveTo(left.dx, left.dy)
                ..lineTo(tip.dx, tip.dy)
                ..lineTo(right.dx, right.dy);
              if (name == 'ClosedArrow' || name == 'RClosedArrow') path.close();
            case 'Square':
              path.addRect(
                Rect.fromCenter(center: tip, width: size, height: size),
              );
            case 'Circle':
              path.addOval(Rect.fromCircle(center: tip, radius: size / 2));
            case 'Diamond':
              path.addPolygon([
                tip + outward * (size / 2),
                tip + normal * (size / 2),
                tip - outward * (size / 2),
                tip - normal * (size / 2),
              ], true);
            case 'Butt':
            case 'Slash':
              final axis = name == 'Butt'
                  ? normal
                  : (normal + outward) / math.sqrt(2);
              canvas.drawLine(
                tip - axis * (size / 2),
                tip + axis * (size / 2),
                stroke,
              );
              return;
            default:
              return;
          }
          if (fill != null && name != 'OpenArrow' && name != 'ROpenArrow') {
            canvas.drawPath(path, Paint()..color = paintColor(fill));
          }
          canvas.drawPath(path, stroke);
        }

        ending(a, -unit, lineStartEnding);
        ending(b, unit, lineEndEnding);
      case AnnotationSubtype.stamp:
        final width = (rect.x2 - rect.x1) * scale;
        final height = (rect.y2 - rect.y1) * scale;
        final frame = Rect.fromLTWH(0, 0, width, height);
        final inset = math.min(width, height) * .06;
        final painter = TextPainter(
          text: TextSpan(
            text: stampPreset,
            style: TextStyle(
              color: stroke.color,
              fontSize: math.min(height * .6, width * .27),
              fontWeight: FontWeight.bold,
            ),
          ),
          textDirection: TextDirection.ltr,
        )..layout();
        canvas.save();
        canvas.translate(bounds.center.dx, bounds.center.dy);
        canvas.rotate(geometry.rotation * math.pi / 180);
        canvas.translate(-width / 2, -height / 2);
        canvas.drawRect(frame.deflate(inset), stroke..strokeWidth = inset);
        painter.paint(
          canvas,
          frame.center - Offset(painter.width, painter.height) / 2,
        );
        canvas.restore();
        painter.dispose();
      default:
        break;
    }
  }
}
