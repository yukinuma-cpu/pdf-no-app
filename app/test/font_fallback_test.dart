import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/pdf/font_fallback.dart';
import 'package:pdfrx/pdfrx.dart';

PdfFontQuery q(
  String face, {
  PdfFontCharset charset = PdfFontCharset.default_,
  int pitchFamily = 0,
}) => PdfFontQuery(
  face: face,
  weight: 400,
  isItalic: false,
  charset: charset,
  pitchFamily: pitchFamily,
);

void main() {
  group('classifyCjkFont', () {
    test('Harano Aji Mincho is serif and Harano Aji Gothic is sans', () {
      expect(classifyCjkFont(q('HaranoAjiMincho-Regular')), (
        script: CjkScript.japanese,
        style: CjkStyle.serif,
      ));
      expect(classifyCjkFont(q('HaranoAjiGothic-Medium')), (
        script: CjkScript.japanese,
        style: CjkStyle.sans,
      ));
    });

    test('ReportLab CID fonts are recognised by name', () {
      expect(classifyCjkFont(q('HeiseiKakuGo-W5')), (
        script: CjkScript.japanese,
        style: CjkStyle.sans,
      ));
      expect(classifyCjkFont(q('HeiseiMin-W3')), (
        script: CjkScript.japanese,
        style: CjkStyle.serif,
      ));
      expect(classifyCjkFont(q('STSong-Light')), (
        script: CjkScript.simplifiedChinese,
        style: CjkStyle.serif,
      ));
      expect(classifyCjkFont(q('MSung-Light')), (
        script: CjkScript.traditionalChinese,
        style: CjkStyle.serif,
      ));
      expect(classifyCjkFont(q('HYSMyeongJo-Medium')), (
        script: CjkScript.korean,
        style: CjkStyle.serif,
      ));
      expect(classifyCjkFont(q('HYGothic-Medium')), (
        script: CjkScript.korean,
        style: CjkStyle.sans,
      ));
    });

    test('Office and subset names', () {
      expect(classifyCjkFont(q('MS-Mincho')), (
        script: CjkScript.japanese,
        style: CjkStyle.serif,
      ));
      expect(classifyCjkFont(q('ABCDEF+MS-PGothic')), (
        script: CjkScript.japanese,
        style: CjkStyle.sans,
      ));
      expect(classifyCjkFont(q('YuGothic-Regular')), (
        script: CjkScript.japanese,
        style: CjkStyle.sans,
      ));
      expect(classifyCjkFont(q('SimSun')), (
        script: CjkScript.simplifiedChinese,
        style: CjkStyle.serif,
      ));
      expect(classifyCjkFont(q('MalgunGothic')), (
        script: CjkScript.korean,
        style: CjkStyle.sans,
      ));
      expect(classifyCjkFont(q('ＭＳ 明朝')), (
        script: CjkScript.japanese,
        style: CjkStyle.serif,
      ));
    });

    test('unknown face falls back to the charset', () {
      expect(classifyCjkFont(q('FooBar', charset: PdfFontCharset.shiftJis)), (
        script: CjkScript.japanese,
        style: CjkStyle.sans,
      ));
      expect(
        classifyCjkFont(
          q('FooBar', charset: PdfFontCharset.hangul, pitchFamily: 16),
        ),
        (script: CjkScript.korean, style: CjkStyle.serif),
      );
      expect(
        classifyCjkFont(q('FooBar', charset: PdfFontCharset.gb2312))?.script,
        CjkScript.simplifiedChinese,
      );
      expect(
        classifyCjkFont(q('FooBar', charset: PdfFontCharset.chineseBig5))
            ?.script,
        CjkScript.traditionalChinese,
      );
    });

    test('Latin and Standard-14 faces are left to PDFium', () {
      for (final face in [
        'Helvetica',
        'Times-Roman',
        'Courier',
        'Arial',
        'CenturyGothic',
        'FranklinGothic-Book',
        'Symbol',
      ]) {
        expect(classifyCjkFont(q(face)), isNull, reason: face);
        expect(
          classifyCjkFont(q(face, charset: PdfFontCharset.ansi)),
          isNull,
          reason: face,
        );
      }
    });
  });

  group('pickAndroidCjkFontFile', () {
    test('prefers Noto CJK collections, serif for serif faces', () {
      final files = {
        '/system/fonts/NotoSansCJK-Regular.ttc',
        '/system/fonts/NotoSerifCJK-Regular.ttc',
        '/system/fonts/DroidSansFallback.ttf',
      };
      expect(
        pickAndroidCjkFontFile((
          script: CjkScript.japanese,
          style: CjkStyle.sans,
        ), files.contains),
        '/system/fonts/NotoSansCJK-Regular.ttc',
      );
      expect(
        pickAndroidCjkFontFile((
          script: CjkScript.korean,
          style: CjkStyle.serif,
        ), files.contains),
        '/system/fonts/NotoSerifCJK-Regular.ttc',
      );
    });

    test('skips missing files and falls back to DroidSansFallback', () {
      final files = {'/system/fonts/DroidSansFallback.ttf'};
      expect(
        pickAndroidCjkFontFile((
          script: CjkScript.japanese,
          style: CjkStyle.serif,
        ), files.contains),
        '/system/fonts/DroidSansFallback.ttf',
      );
      expect(
        pickAndroidCjkFontFile((
          script: CjkScript.japanese,
          style: CjkStyle.serif,
        ), (_) => false),
        isNull,
      );
    });
  });

  test('Android resolver registers the file in place for the missing face', () {
    final resolver = AndroidCjkFontResolver(
      exists: (p) => p == '/system/fonts/NotoSansCJK-Regular.ttc',
    );
    final r = resolver.resolve(
      q('HeiseiKakuGo-W5'),
      const PdfFontResolveContext(),
    );
    expect(r?.fontFilePath, '/system/fonts/NotoSansCJK-Regular.ttc');
    expect(r?.targetFace, 'HeiseiKakuGo-W5');
    expect(
      resolver.resolve(q('Helvetica'), const PdfFontResolveContext()),
      isNull,
    );
  });

  test('iOS names cover every script', () {
    for (final script in CjkScript.values) {
      for (final style in CjkStyle.values) {
        expect(iosCjkFontNames((script: script, style: style)), isNotEmpty);
      }
    }
  });
}
