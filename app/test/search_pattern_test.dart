import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/pdf/search_pattern.dart';

bool _finds(String query, String text) =>
    widthInsensitivePattern(query).hasMatch(text);

void main() {
  test('full-width query finds half-width text and the other way round', () {
    expect(_finds('１２３４５', 'Second line 12345'), isTrue);
    expect(_finds('ＰＤＦ', 'a pdf file'), isTrue);
    expect(_finds('PDF', '全角のＰＤＦ'), isTrue);
    expect(_finds('line　one', 'OCR sample line one'), isTrue);
    expect(_finds('line one', 'line　one'), isTrue);
  });

  test('other characters still match exactly', () {
    expect(_finds('検索', '全文検索'), isTrue);
    expect(_finds('検索', '全文検査'), isFalse);
    expect(_finds('12345', '1234'), isFalse);
  });

  test('regex metacharacters are literal in either width', () {
    for (final q in [
      'a.b',
      'ａ．ｂ',
      '(1)',
      '[x]',
      r'\',
      '^-]',
      r'$5',
      '*',
      '＊',
    ]) {
      expect(() => widthInsensitivePattern(q), returnsNormally, reason: q);
    }
    expect(_finds('a.b', 'axb'), isFalse);
    expect(_finds('a.b', 'ａ．ｂ'), isTrue);
    expect(_finds('[x]', 'see [x] here'), isTrue);
    expect(_finds(r'\', r'C:\dir'), isTrue);
    expect(_finds('^-]', 'x^-]y'), isTrue);
    expect(_finds('＊', 'a*b'), isTrue);
  });

  test('characters outside the BMP are kept whole', () {
    expect(_finds('𠮷野家', '𠮷野家へ'), isTrue);
  });
}
