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
}
