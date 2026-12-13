import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';
import 'package:pdf_no_app/src/rust/api/editor_api.dart';
import 'package:pdfrx/pdfrx.dart';

import 'acceptance_support.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initRust);

  testWidgets('four annotation types survive save and reopen', (tester) async {
    final directory = await Directory.systemTemp.createTemp('annotation-save-');
    addTearDown(() => directory.delete(recursive: true));
    final source = '${directory.path}/blank.pdf';
    final output = '${directory.path}/annotated.pdf';
    const pageCount = 2;
    final editor = await EditorSession.createBlank(
      width: 300,
      height: 400,
      pageCount: pageCount,
      workspace: directory.path,
    );
    try {
      await editor.save(path: source);
    } finally {
      editor.dispose();
    }

    const freeText = 'テキスト注釈 ABC 123';
    const annotations = [
      AnnotationDto(
        id: '',
        page: 0,
        rect: RectDto(x1: 24, y1: 340, x2: 48, y2: 364),
        opacity: 1,
        contents: '確認用の付箋',
        subtype: AnnotationSubtype.text,
        quadPoints: [],
        strokes: [],
        borderWidth: 0,
        fontSize: 0,
        icon: 'Note',
      ),
      AnnotationDto(
        id: '',
        page: 0,
        rect: RectDto(x1: 24, y1: 274, x2: 105, y2: 318),
        color: ColorDto(r: 1, g: 0, b: 0),
        opacity: 1,
        contents: 'Ink stroke',
        subtype: AnnotationSubtype.ink,
        quadPoints: [],
        strokes: [
          [PointDto(x: 26, y: 276), PointDto(x: 103, y: 316)],
        ],
        borderWidth: 2,
        fontSize: 0,
      ),
      AnnotationDto(
        id: '',
        page: 0,
        rect: RectDto(x1: 24, y1: 200, x2: 224, y2: 248),
        opacity: 1,
        contents: freeText,
        subtype: AnnotationSubtype.freeText,
        quadPoints: [],
        strokes: [],
        borderWidth: 0,
        text: freeText,
        fontSize: 14,
        textColor: ColorDto(r: 0, g: 0, b: 0),
      ),
      AnnotationDto(
        id: '',
        page: 0,
        rect: RectDto(x1: 24, y1: 160, x2: 144, y2: 178),
        color: ColorDto(r: 1, g: 1, b: 0),
        opacity: 0.5,
        contents: 'Highlighted region',
        subtype: AnnotationSubtype.highlight,
        quadPoints: [
          QuadDto(
            points: [
              PointDto(x: 24, y: 178),
              PointDto(x: 144, y: 178),
              PointDto(x: 24, y: 160),
              PointDto(x: 144, y: 160),
            ],
          ),
        ],
        strokes: [],
        borderWidth: 0,
        fontSize: 0,
      ),
    ];

    final session = await AnnotationSession.open(path: source);
    try {
      expect(await session.pageCount(), pageCount);
      for (final annotation in annotations) {
        await session.add(annotation: annotation);
      }
      await session.save(path: output);
    } finally {
      session.dispose();
    }

    final reopened = await AnnotationSession.open(path: output);
    addTearDown(reopened.dispose);
    expect(await reopened.pageCount(), pageCount);
    final saved = await reopened.listPage(page: 0);
    expect(
      saved.map((annotation) => (annotation.subtype, annotation.contents)),
      unorderedEquals(
        annotations.map(
          (annotation) => (annotation.subtype, annotation.contents),
        ),
      ),
    );

    await pdfrxFlutterInitialize();
    final document = await PdfDocument.openFile(
      output,
      useProgressiveLoading: false,
    );
    addTearDown(document.dispose);
    expect(document.pages, hasLength(pageCount));
    final bitmap = await document.pages.first.render(
      backgroundColor: 0xffffffff,
    );
    if (bitmap == null) {
      fail('PDFium did not render the saved PDF');
    }
    try {
      expect(bitmap.width, greaterThan(0));
      expect(bitmap.height, greaterThan(0));
      expect(bitmap.pixels, hasLength(bitmap.width * bitmap.height * 4));
    } finally {
      bitmap.dispose();
    }
  });
}
