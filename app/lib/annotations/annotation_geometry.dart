import 'dart:math' as math;
import 'dart:ui';

import '../src/rust/api/annotation_api.dart';

class PageGeometry {
  const PageGeometry({required this.cropBox, required this.rotation});

  final RectDto cropBox;
  final int rotation;

  Size get displaySize {
    final width = cropBox.x2 - cropBox.x1;
    final height = cropBox.y2 - cropBox.y1;
    return rotation == 90 || rotation == 270
        ? Size(height, width)
        : Size(width, height);
  }
}

// PdfPageView uses the dimensions from FPDF_GetPageWidthF/HeightF, which
// already include FPDFPage_GetRotation. Map the display's top-left, y-down
// coordinates to the unrotated, y-up PDF user space used by annotations.
PointDto pdfPointFromLocal(Offset point, PageGeometry page, Size display) {
  final u = point.dx / display.width;
  final v = point.dy / display.height;
  final (x, y) = switch (page.rotation) {
    90 => (v, u),
    180 => (1 - u, v),
    270 => (1 - v, 1 - u),
    _ => (u, 1 - v),
  };
  final box = page.cropBox;
  return PointDto(
    x: box.x1 + x * (box.x2 - box.x1),
    y: box.y1 + y * (box.y2 - box.y1),
  );
}

Offset localFromPdfPoint(PointDto point, PageGeometry page, Size display) {
  final box = page.cropBox;
  final x = (point.x - box.x1) / (box.x2 - box.x1);
  final y = (point.y - box.y1) / (box.y2 - box.y1);
  final (u, v) = switch (page.rotation) {
    90 => (y, x),
    180 => (1 - x, y),
    270 => (1 - y, 1 - x),
    _ => (x, 1 - y),
  };
  return Offset(u * display.width, v * display.height);
}

Rect localFromPdfRect(RectDto rect, PageGeometry page, Size display) =>
    Rect.fromPoints(
      localFromPdfPoint(PointDto(x: rect.x1, y: rect.y2), page, display),
      localFromPdfPoint(PointDto(x: rect.x2, y: rect.y1), page, display),
    );

RectDto pdfRectBetween(PointDto a, PointDto b) => RectDto(
  x1: math.min(a.x, b.x),
  y1: math.min(a.y, b.y),
  x2: math.max(a.x, b.x),
  y2: math.max(a.y, b.y),
);

RectDto anchoredAnnotationRect(
  PointDto anchor,
  PageGeometry page,
  Size extent,
) {
  final size = page.displaySize;
  final width = math.min(extent.width, size.width);
  final height = math.min(extent.height, size.height);
  final local = localFromPdfPoint(anchor, page, size);
  final left = math.min(math.max(local.dx, 0.0), size.width - width);
  final top = math.min(math.max(local.dy, 0.0), size.height - height);
  return pdfRectBetween(
    pdfPointFromLocal(Offset(left, top), page, size),
    pdfPointFromLocal(Offset(left + width, top + height), page, size),
  );
}
