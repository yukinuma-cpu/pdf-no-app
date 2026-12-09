import 'dart:math' as math;
import 'dart:typed_data';

/// 印刷前の PDF 検証で検出される問題。
enum PdfPrintIssue { empty, unreadable, passwordProtected }

const _maxHeaderSearchBytes = 1024;
const _maxTailSearchBytes = 256 * 1024;
const _maxDictScanBytes = 256 * 1024;
const _maxXrefHops = 64;

/// PDF バイト列を軽量検査し、空・破損/非PDF・暗号化（パスワード保護）を判定する。
/// 印刷可能と判定できた場合は `null` を返す。
PdfPrintIssue? validatePdfForPrint(Uint8List bytes) {
  if (bytes.isEmpty) return PdfPrintIssue.empty;

  final headerOffset = _findHeaderOffset(bytes);
  if (headerOffset == null) return PdfPrintIssue.unreadable;

  final startXrefOffset = _findLastStartXrefOffset(bytes);
  var foundStructure = false;

  if (startXrefOffset != null) {
    final queue = <int>[headerOffset + startXrefOffset];
    if (headerOffset > 0) queue.add(startXrefOffset);
    final visited = <int>{};

    while (queue.isNotEmpty && visited.length < _maxXrefHops) {
      final offset = queue.removeAt(0);
      if (offset < 0 || offset >= bytes.length || !visited.add(offset)) {
        continue;
      }
      final dict = _parseXrefOrTrailerDictAt(bytes, offset);
      if (dict == null) continue;
      foundStructure = true;
      if (dict.hasEncrypt) return PdfPrintIssue.passwordProtected;

      void enqueue(int? target) {
        if (target == null || target < 0) return;
        queue.add(headerOffset + target);
        if (headerOffset > 0) queue.add(target);
      }

      enqueue(dict.xrefStm);
      enqueue(dict.prev);
    }
  }

  if (!foundStructure) {
    final trailerDict = _findLastTrailerDict(bytes);
    if (trailerDict != null) {
      foundStructure = true;
      if (trailerDict.hasEncrypt) return PdfPrintIssue.passwordProtected;
    }
  }

  if (!foundStructure) return PdfPrintIssue.unreadable;
  return null;
}

class _DictScan {
  const _DictScan({
    required this.hasEncrypt,
    required this.prev,
    required this.xrefStm,
  });

  final bool hasEncrypt;
  final int? prev;
  final int? xrefStm;
}

int? _findHeaderOffset(Uint8List bytes) {
  final limit = math.min(bytes.length, _maxHeaderSearchBytes);
  // `%PDF-X.Y` requires at least 8 bytes.
  for (var i = 0; i <= limit - 8; i++) {
    if (bytes[i] == 0x25 && // %
        bytes[i + 1] == 0x50 && // P
        bytes[i + 2] == 0x44 && // D
        bytes[i + 3] == 0x46 && // F
        bytes[i + 4] == 0x2D && // -
        _isDigit(bytes[i + 5]) &&
        bytes[i + 6] == 0x2E && // .
        _isDigit(bytes[i + 7])) {
      return i;
    }
  }
  return null;
}

int? _findLastStartXrefOffset(Uint8List bytes) {
  const keyword = [0x73, 0x74, 0x61, 0x72, 0x74, 0x78, 0x72, 0x65, 0x66];
  final minPos = math.max(0, bytes.length - _maxTailSearchBytes);
  for (var i = bytes.length - keyword.length; i >= minPos; i--) {
    if (!_matchesWord(bytes, i, keyword)) continue;
    var pos = _skipWsAndComments(bytes, i + keyword.length, bytes.length);
    final parsed = _parseNonNegativeInt(bytes, pos, bytes.length);
    if (parsed != null) return parsed.value;
  }
  return null;
}

_DictScan? _parseXrefOrTrailerDictAt(Uint8List bytes, int offset) {
  final pos = _skipWsAndComments(bytes, offset, bytes.length);
  if (pos >= bytes.length) return null;

  const xrefWord = [0x78, 0x72, 0x65, 0x66]; // xref
  if (_matchesKeywordAt(bytes, pos, xrefWord)) {
    final afterTrailer = _skipXrefTableToTrailer(bytes, pos + xrefWord.length);
    if (afterTrailer < 0) return null;
    final dictPos = _skipWsAndComments(bytes, afterTrailer, bytes.length);
    return _parseTopLevelDict(bytes, dictPos);
  }

  final dictPos = _parseObjectHeaderToDict(bytes, pos);
  if (dictPos == null) return null;
  return _parseTopLevelDict(bytes, dictPos);
}

_DictScan? _findLastTrailerDict(Uint8List bytes) {
  const trailerWord = [0x74, 0x72, 0x61, 0x69, 0x6C, 0x65, 0x72]; // trailer
  final minPos = math.max(0, bytes.length - _maxTailSearchBytes);
  for (var i = bytes.length - trailerWord.length; i >= minPos; i--) {
    if (!_matchesWord(bytes, i, trailerWord)) continue;
    final dictPos = _skipWsAndComments(
      bytes,
      i + trailerWord.length,
      bytes.length,
    );
    final dict = _parseTopLevelDict(bytes, dictPos);
    if (dict != null) return dict;
  }
  return null;
}

int _skipXrefTableToTrailer(Uint8List bytes, int start) {
  const trailerWord = [0x74, 0x72, 0x61, 0x69, 0x6C, 0x65, 0x72]; // trailer
  var pos = start;
  while (pos < bytes.length) {
    pos = _skipWsAndComments(bytes, pos, bytes.length);
    if (pos >= bytes.length) return -1;
    if (_matchesKeywordAt(bytes, pos, trailerWord)) {
      return pos + trailerWord.length;
    }
    final byte = bytes[pos];
    if (_isDigit(byte) || byte == 0x6E || byte == 0x66) {
      pos++;
    } else {
      return -1;
    }
  }
  return -1;
}

int? _parseObjectHeaderToDict(Uint8List bytes, int start) {
  final objNum = _parseNonNegativeInt(bytes, start, bytes.length);
  if (objNum == null) return null;
  final genStart = _skipWsAndComments(bytes, objNum.next, bytes.length);
  final genNum = _parseNonNegativeInt(bytes, genStart, bytes.length);
  if (genNum == null) return null;
  final objWordStart = _skipWsAndComments(bytes, genNum.next, bytes.length);
  const objWord = [0x6F, 0x62, 0x6A]; // obj
  if (!_matchesKeywordAt(bytes, objWordStart, objWord)) return null;
  final dictPos = _skipWsAndComments(
    bytes,
    objWordStart + objWord.length,
    bytes.length,
  );
  if (dictPos + 1 >= bytes.length ||
      bytes[dictPos] != 0x3C ||
      bytes[dictPos + 1] != 0x3C) {
    return null;
  }
  return dictPos;
}

_DictScan? _parseTopLevelDict(Uint8List bytes, int start) {
  if (start + 1 >= bytes.length ||
      bytes[start] != 0x3C ||
      bytes[start + 1] != 0x3C) {
    return null;
  }
  final limit = math.min(bytes.length, start + _maxDictScanBytes);
  var pos = start + 2;
  var hasEncrypt = false;
  int? prev;
  int? xrefStm;

  while (pos < limit) {
    pos = _skipWsAndComments(bytes, pos, limit);
    if (pos + 1 < limit && bytes[pos] == 0x3E && bytes[pos + 1] == 0x3E) {
      return _DictScan(hasEncrypt: hasEncrypt, prev: prev, xrefStm: xrefStm);
    }
    if (pos >= limit || bytes[pos] != 0x2F) return null;
    final key = _readPdfName(bytes, pos, limit);
    pos = _skipWsAndComments(bytes, key.next, limit);
    if (pos >= limit) return null;
    if (pos + 1 < limit && bytes[pos] == 0x3E && bytes[pos + 1] == 0x3E) {
      return null;
    }

    if (key.name == 'Encrypt') {
      const nullWord = [0x6E, 0x75, 0x6C, 0x6C]; // null
      if (!_matchesKeywordAt(bytes, pos, nullWord)) {
        hasEncrypt = true;
      }
    } else if (key.name == 'Prev') {
      final parsed = _parseNonNegativeInt(bytes, pos, limit);
      if (parsed != null) prev = parsed.value;
    } else if (key.name == 'XRefStm') {
      final parsed = _parseNonNegativeInt(bytes, pos, limit);
      if (parsed != null) xrefStm = parsed.value;
    }

    final nextPos = _skipPdfValue(bytes, pos, limit, 0);
    if (nextPos == null || nextPos <= pos) return null;
    pos = nextPos;
  }
  return null;
}

int? _skipPdfValue(Uint8List bytes, int start, int limit, int depth) {
  if (depth > 32) return null;
  var pos = _skipWsAndComments(bytes, start, limit);
  if (pos >= limit) return null;
  final b = bytes[pos];

  if (b == 0x3C && pos + 1 < limit && bytes[pos + 1] == 0x3C) {
    return _skipNestedDict(bytes, pos, limit, depth + 1);
  }
  if (b == 0x3C) {
    pos++;
    while (pos < limit && bytes[pos] != 0x3E) {
      pos++;
    }
    return pos < limit ? pos + 1 : null;
  }
  if (b == 0x28) {
    return _skipLiteralString(bytes, pos, limit);
  }
  if (b == 0x5B) {
    return _skipArray(bytes, pos, limit, depth + 1);
  }
  if (b == 0x2F) {
    return _readPdfName(bytes, pos, limit).next;
  }

  // Indirect reference `N G R` or regular token (number, bool, null).
  final firstInt = _parseNonNegativeInt(bytes, pos, limit);
  if (firstInt != null) {
    final genStart = _skipWsAndComments(bytes, firstInt.next, limit);
    final genInt = _parseNonNegativeInt(bytes, genStart, limit);
    if (genInt != null) {
      final rPos = _skipWsAndComments(bytes, genInt.next, limit);
      if (rPos < limit &&
          bytes[rPos] == 0x52 &&
          (rPos + 1 >= limit || _isDelimiterOrWs(bytes[rPos + 1]))) {
        return rPos + 1;
      }
    }
    return firstInt.next;
  }

  while (pos < limit && !_isDelimiterOrWs(bytes[pos])) {
    pos++;
  }
  return pos;
}

int? _skipNestedDict(Uint8List bytes, int start, int limit, int depth) {
  var pos = start + 2;
  while (pos < limit) {
    pos = _skipWsAndComments(bytes, pos, limit);
    if (pos + 1 < limit && bytes[pos] == 0x3E && bytes[pos + 1] == 0x3E) {
      return pos + 2;
    }
    final nextPos = _skipPdfValue(bytes, pos, limit, depth);
    if (nextPos == null || nextPos <= pos) return null;
    pos = nextPos;
  }
  return null;
}

int? _skipArray(Uint8List bytes, int start, int limit, int depth) {
  var pos = start + 1;
  while (pos < limit) {
    pos = _skipWsAndComments(bytes, pos, limit);
    if (pos < limit && bytes[pos] == 0x5D) return pos + 1; // ]
    final nextPos = _skipPdfValue(bytes, pos, limit, depth);
    if (nextPos == null || nextPos <= pos) return null;
    pos = nextPos;
  }
  return null;
}

int? _skipLiteralString(Uint8List bytes, int start, int limit) {
  var pos = start + 1;
  var parens = 1;
  while (pos < limit && parens > 0) {
    final b = bytes[pos++];
    if (b == 0x5C) {
      // Backslash escapes the next byte.
      if (pos < limit) pos++;
    } else if (b == 0x28) {
      parens++;
    } else if (b == 0x29) {
      parens--;
    }
  }
  return parens == 0 ? pos : null;
}

({String name, int next}) _readPdfName(Uint8List bytes, int start, int limit) {
  var pos = start + 1; // skip '/'
  final out = <int>[];
  while (pos < limit && !_isDelimiterOrWs(bytes[pos])) {
    final b = bytes[pos++];
    if (b == 0x23 && pos + 1 < limit) {
      final hi = _hexValue(bytes[pos]);
      final lo = _hexValue(bytes[pos + 1]);
      if (hi >= 0 && lo >= 0) {
        out.add((hi << 4) | lo);
        pos += 2;
        continue;
      }
    }
    out.add(b);
  }
  return (name: String.fromCharCodes(out), next: pos);
}

({int value, int next})? _parseNonNegativeInt(
  Uint8List bytes,
  int start,
  int limit,
) {
  if (start >= limit || !_isDigit(bytes[start])) return null;
  var pos = start;
  var value = 0;
  while (pos < limit && _isDigit(bytes[pos])) {
    final digit = bytes[pos] - 0x30;
    if (value > (0x7FFFFFFFFFFFFFFF - digit) ~/ 10) return null;
    value = value * 10 + digit;
    pos++;
  }
  if (pos < limit && !_isDelimiterOrWs(bytes[pos])) return null;
  return (value: value, next: pos);
}

int _skipWsAndComments(Uint8List bytes, int start, int limit) {
  var pos = start;
  while (pos < limit) {
    final b = bytes[pos];
    if (_isWhitespace(b)) {
      pos++;
    } else if (b == 0x25) {
      // Comment until CR or LF.
      pos++;
      while (pos < limit && bytes[pos] != 0x0A && bytes[pos] != 0x0D) {
        pos++;
      }
    } else {
      break;
    }
  }
  return pos;
}

bool _matchesWord(Uint8List bytes, int pos, List<int> word) {
  if (pos > 0 && !_isDelimiterOrWs(bytes[pos - 1])) return false;
  return _matchesKeywordAt(bytes, pos, word);
}

bool _matchesKeywordAt(Uint8List bytes, int pos, List<int> word) {
  if (pos < 0 || pos + word.length > bytes.length) return false;
  for (var i = 0; i < word.length; i++) {
    if (bytes[pos + i] != word[i]) return false;
  }
  final end = pos + word.length;
  return end == bytes.length || _isDelimiterOrWs(bytes[end]);
}

bool _isDigit(int b) => b >= 0x30 && b <= 0x39;

int _hexValue(int b) {
  if (b >= 0x30 && b <= 0x39) return b - 0x30;
  if (b >= 0x41 && b <= 0x46) return b - 0x41 + 10;
  if (b >= 0x61 && b <= 0x66) return b - 0x61 + 10;
  return -1;
}

bool _isWhitespace(int b) =>
    b == 0x00 || b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D || b == 0x20;

bool _isDelimiterOrWs(int b) =>
    _isWhitespace(b) ||
    b == 0x28 || // (
    b == 0x29 || // )
    b == 0x3C || // <
    b == 0x3E || // >
    b == 0x5B || // [
    b == 0x5D || // ]
    b == 0x7B || // {
    b == 0x7D || // }
    b == 0x2F || // /
    b == 0x25; // %
