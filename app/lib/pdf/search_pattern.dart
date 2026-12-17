/// Text search that treats full-width and half-width forms as the same.
///
/// Japanese keyboards often type full-width digits and letters ("１２３",
/// "ＰＤＦ"), while PDFs usually hold the half-width ones, and the other way
/// round. Each ASCII character of the query matches either form; the
/// ideographic space matches an ASCII space.
library;

const _fullWidthOffset = 0xFEE0;

/// A case-insensitive pattern for [query] that matches both widths.
RegExp widthInsensitivePattern(String query) {
  final out = StringBuffer();
  for (final rune in query.runes) {
    final half = _halfWidth(rune);
    if (half == 0x20) {
      out.write('[ 　]');
    } else if (half > 0x20 && half < 0x7F) {
      out
        ..write('[')
        ..write(_classChar(half))
        ..write(String.fromCharCode(half + _fullWidthOffset))
        ..write(']');
    } else {
      out.write(RegExp.escape(String.fromCharCode(rune)));
    }
  }
  return RegExp(out.toString(), caseSensitive: false, unicode: true);
}

/// The ASCII form of a full-width character or ideographic space, else [rune].
int _halfWidth(int rune) {
  if (rune == 0x3000) return 0x20;
  if (rune >= 0xFF01 && rune <= 0xFF5E) return rune - _fullWidthOffset;
  return rune;
}

/// [rune] escaped for use inside a character class.
String _classChar(int rune) {
  final c = String.fromCharCode(rune);
  return r'\]^-['.contains(c) ? '\\$c' : c;
}
