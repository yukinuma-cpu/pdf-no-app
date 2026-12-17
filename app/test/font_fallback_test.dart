import 'dart:io';

import 'package:flutter/services.dart';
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

  test(
    'Android resolver registers the regional file for the missing face',
    () async {
      final asked = <String>[];
      final resolver = AndroidCjkFontResolver(
        exists: (p) => p == '/system/fonts/NotoSansCJK-Regular.ttc',
        regionalFile: (path, script) async {
          asked.add('$path ${script.name}');
          return script == CjkScript.japanese ? path : '/cache/$script.otf';
        },
      );
      final ja = await resolver.resolve(
        q('HeiseiKakuGo-W5'),
        const PdfFontResolveContext(),
      );
      expect(ja?.fontFilePath, '/system/fonts/NotoSansCJK-Regular.ttc');
      expect(ja?.targetFace, 'HeiseiKakuGo-W5');
      final sc = await resolver.resolve(
        q('STHeiti', charset: PdfFontCharset.gb2312),
        const PdfFontResolveContext(),
      );
      expect(sc?.fontFilePath, '/cache/${CjkScript.simplifiedChinese}.otf');
      expect(asked, [
        '/system/fonts/NotoSansCJK-Regular.ttc japanese',
        '/system/fonts/NotoSansCJK-Regular.ttc simplifiedChinese',
      ]);
      expect(
        await resolver.resolve(q('Helvetica'), const PdfFontResolveContext()),
        isNull,
      );
    },
  );

  test('iOS fonts cover every script; Chinese only from the bundled Noto', () {
    for (final script in CjkScript.values) {
      for (final style in CjkStyle.values) {
        final fonts = iosCjkFonts((script: script, style: style));
        expect(fonts, isNotEmpty);
        if (script == CjkScript.simplifiedChinese ||
            script == CjkScript.traditionalChinese) {
          expect(fonts.every((font) => font.bundled), isTrue);
          expect(
            fonts.any((font) => font.name.startsWith('PingFang')),
            isFalse,
          );
        }
      }
    }
    expect(
      iosCjkFonts((script: CjkScript.simplifiedChinese, style: CjkStyle.serif))
          .first
          .name,
      'NotoSansSC-Regular',
    );
    expect(
      iosCjkFonts((script: CjkScript.traditionalChinese, style: CjkStyle.sans))
          .first
          .name,
      'NotoSansTC-Regular',
    );
  });

  group('IosCjkFontResolver', () {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('pdfnoapp/system_fonts');
    late Directory dir;
    late List<String> calls;

    setUp(() {
      dir = Directory.systemTemp.createTempSync('ios-fonts');
      File('${dir.path}/NotoSansTC-Regular.otf').writeAsBytesSync([0]);
      File('${dir.path}/HiraginoSans-W3.ttc').writeAsBytesSync([0]);
      calls = [];
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
            final name = (call.arguments as Map)['name'] as String;
            calls.add('${call.method} $name');
            return switch ((call.method, name)) {
              ('bundledFontFile', 'NotoSansTC-Regular') =>
                '${dir.path}/NotoSansTC-Regular.otf',
              ('fontFile', 'HiraginoSans-W3') =>
                '${dir.path}/HiraginoSans-W3.ttc',
              ('fontInfo', _) => 'actual=- file=- tables=',
              _ => null,
            };
          });
    });

    tearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
      dir.deleteSync(recursive: true);
    });

    test('Traditional Chinese uses the bundled file in place', () async {
      final r = await IosCjkFontResolver().resolve(
        q('MSung-Light', charset: PdfFontCharset.chineseBig5),
        const PdfFontResolveContext(),
      );
      expect(r?.fontFilePath, '${dir.path}/NotoSansTC-Regular.otf');
      expect(r?.targetFace, 'MSung-Light');
      expect(calls, ['bundledFontFile NotoSansTC-Regular']);
    });

    test('Japanese uses the system font in place', () async {
      final r = await IosCjkFontResolver().resolve(
        q('HeiseiKakuGo-W5'),
        const PdfFontResolveContext(),
      );
      expect(r?.fontFilePath, '${dir.path}/HiraginoSans-W3.ttc');
      expect(calls, ['fontFile HiraginoSans-W3']);
    });

    test('Korean without a usable system font stays unresolved', () async {
      final r = await IosCjkFontResolver().resolve(
        q('HYGothic-Medium', charset: PdfFontCharset.hangul),
        const PdfFontResolveContext(),
      );
      expect(r, isNull);
      expect(calls, [
        'fontFile AppleSDGothicNeo-Regular',
        'fontInfo AppleSDGothicNeo-Regular',
      ]);
    });
  });
}
