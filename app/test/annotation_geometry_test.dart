import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/annotations/annotation_geometry.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';

void main() {
  for (final origin in [Offset.zero, const Offset(100, 200)]) {
    for (final (rotation, corner) in [
      (0, const Offset(0, 300)),
      (90, Offset.zero),
      (180, const Offset(200, 0)),
      (270, const Offset(200, 300)),
    ]) {
      final page = PageGeometry(
        cropBox: RectDto(
          x1: origin.dx,
          y1: origin.dy,
          x2: origin.dx + 200,
          y2: origin.dy + 300,
        ),
        rotation: rotation,
      );
      final display = page.displaySize * 2;

      test('round-trips points at $origin with $rotation degrees', () {
        final local = Offset(display.width / 4, display.height * 3 / 8);
        final pdf = pdfPointFromLocal(local, page, display);
        expect(localFromPdfPoint(pdf, page, display), local);
        final absolute = PointDto(x: origin.dx + 50, y: origin.dy + 75);
        expect(
          pdfPointFromLocal(
            localFromPdfPoint(absolute, page, display),
            page,
            display,
          ),
          absolute,
        );
      });

      test('maps display top-left at $origin with $rotation degrees', () {
        final expected = origin + corner;
        expect(
          pdfPointFromLocal(Offset.zero, page, display),
          PointDto(x: expected.dx, y: expected.dy),
        );
      });

      test('normalizes a reverse drag at $origin with $rotation degrees', () {
        const topLeft = Offset(40, 60);
        const bottomRight = Offset(160, 240);
        final rect = pdfRectBetween(
          pdfPointFromLocal(bottomRight, page, display),
          pdfPointFromLocal(topLeft, page, display),
        );
        expect(rect.x1, lessThan(rect.x2));
        expect(rect.y1, lessThan(rect.y2));
        final local = localFromPdfRect(rect, page, display);
        expect(local.left, closeTo(topLeft.dx, 1e-9));
        expect(local.top, closeTo(topLeft.dy, 1e-9));
        expect(local.right, closeTo(bottomRight.dx, 1e-9));
        expect(local.bottom, closeTo(bottomRight.dy, 1e-9));
      });
    }
  }

  test('fits the default text box within an offset rotated page', () {
    const page = PageGeometry(
      cropBox: RectDto(x1: 100, y1: 200, x2: 130, y2: 280),
      rotation: 90,
    );
    expect(
      anchoredAnnotationRect(
        const PointDto(x: 110, y: 220),
        page,
        const Size(160, 48),
      ),
      page.cropBox,
    );
  });
}
