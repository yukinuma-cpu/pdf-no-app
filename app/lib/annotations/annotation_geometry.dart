import 'dart:math' as math;
import 'dart:ui';

import '../src/rust/api/annotation_api.dart';

/// Converts a point relative to the displayed bounds of an unrotated page.
PointDto pdfPointFromLocal(Offset point, Size page, Size display) => PointDto(
  x: point.dx * page.width / display.width,
  y: (display.height - point.dy) * page.height / display.height,
);

Offset localFromPdfPoint(PointDto point, Size page, Size display) => Offset(
  point.x * display.width / page.width,
  (page.height - point.y) * display.height / page.height,
);

Rect localFromPdfRect(RectDto rect, Size page, Size display) => Rect.fromPoints(
  localFromPdfPoint(PointDto(x: rect.x1, y: rect.y2), page, display),
  localFromPdfPoint(PointDto(x: rect.x2, y: rect.y1), page, display),
);

RectDto pdfRectBetween(PointDto a, PointDto b) => RectDto(
  x1: math.min(a.x, b.x),
  y1: math.min(a.y, b.y),
  x2: math.max(a.x, b.x),
  y2: math.max(a.y, b.y),
);

RectDto defaultFreeTextRect(PointDto anchor, Size page) {
  final width = math.min(160.0, page.width);
  final height = math.min(48.0, page.height);
  final left = math.min(anchor.x, page.width - width);
  final top = math.max(anchor.y, height);
  return RectDto(x1: left, y1: top - height, x2: left + width, y2: top);
}
