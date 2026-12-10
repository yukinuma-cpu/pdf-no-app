import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/annotations/annotation_geometry.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';

void main() {
  const page = Size(200, 300);
  const display = Size(400, 600);

  test('round-trips PDF and display points', () {
    const local = Offset(52, 120);
    final pdf = pdfPointFromLocal(local, page, display);
    expect(localFromPdfPoint(pdf, page, display), local);
  });

  test('reverses the vertical axis', () {
    expect(
      pdfPointFromLocal(Offset.zero, page, display),
      const PointDto(x: 0, y: 300),
    );
    expect(
      pdfPointFromLocal(const Offset(400, 600), page, display),
      const PointDto(x: 200, y: 0),
    );
  });

  test('scales with the displayed page size', () {
    const point = PointDto(x: 40, y: 240);
    expect(
      localFromPdfPoint(point, page, const Size(100, 150)),
      const Offset(20, 30),
    );
    expect(localFromPdfPoint(point, page, display), const Offset(80, 120));
  });

  test('normalizes a reverse text-box drag and maps it to the display', () {
    final rect = pdfRectBetween(
      const PointDto(x: 180, y: 80),
      const PointDto(x: 20, y: 160),
    );
    expect(rect, const RectDto(x1: 20, y1: 80, x2: 180, y2: 160));
    expect(
      localFromPdfRect(rect, page, display),
      const Rect.fromLTRB(40, 280, 360, 440),
    );
  });

  test('fits the default text box within the page', () {
    expect(
      defaultFreeTextRect(const PointDto(x: 185, y: 10), page),
      const RectDto(x1: 40, y1: 0, x2: 200, y2: 48),
    );
    expect(
      defaultFreeTextRect(const PointDto(x: 20, y: 20), const Size(80, 30)),
      const RectDto(x1: 0, y1: 0, x2: 80, y2: 30),
    );
  });
}
