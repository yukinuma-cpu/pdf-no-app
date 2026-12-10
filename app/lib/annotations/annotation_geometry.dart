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
