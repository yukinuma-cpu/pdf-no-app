import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:pdfrx/pdfrx.dart';

/// CJK script a missing PDF font is meant for.
enum CjkScript { japanese, simplifiedChinese, traditionalChinese, korean }

/// Broad design class of the missing face.
enum CjkStyle { sans, serif }

typedef CjkFontRequest = ({CjkScript script, CjkStyle style});

/// Decides whether a font PDFium could not find needs a CJK substitute.
///
/// PDFium substitutes Latin and Standard-14 faces with its own built-in fonts,
/// but has no CJK glyphs of its own, so non-embedded CJK text renders blank
/// unless a CJK font is supplied. Latin faces are left to PDFium.
CjkFontRequest? classifyCjkFont(PdfFontQuery query) {
  final raw = _stripSubset(query.face);
  final face = raw.replaceAll(RegExp('[^A-Za-z0-9]+'), '').toLowerCase();
  final known = _classifyByName(face, raw);
  if (known != null) return known;
  final script = switch (query.charset) {
    PdfFontCharset.shiftJis => CjkScript.japanese,
    PdfFontCharset.gb2312 => CjkScript.simplifiedChinese,
    PdfFontCharset.chineseBig5 => CjkScript.traditionalChinese,
    PdfFontCharset.hangul => CjkScript.korean,
    _ => null,
  };
  if (script == null) return null;
  return (
    script: script,
    style:
        _styleFromName(face) ??
        (query.isRoman ? CjkStyle.serif : CjkStyle.sans),
  );
}

String _stripSubset(String face) {
  final plus = face.indexOf('+');
  return plus == 6 ? face.substring(plus + 1) : face;
}

CjkStyle? _styleFromName(String face) {
  for (final word in _serifWords) {
    if (face.contains(word)) return CjkStyle.serif;
  }
  for (final word in _sansWords) {
    if (face.contains(word)) return CjkStyle.sans;
  }
  return null;
}

const _serifWords = [
  'mincho',
  'min',
  'song',
  'ming',
  'myeongjo',
  'myungjo',
  'batang',
  'gungsuh',
  'kai',
  'fangsong',
  'serif',
];
const _sansWords = [
  'gothic',
  'goth',
  'kakugo',
  'hei',
  'gulim',
  'dotum',
  'sans',
  'yahei',
  'jhenghei',
];

CjkFontRequest? _classifyByName(String face, String raw) {
  // Names written in the script itself (e.g. Shift-JIS decoded face names).
  if (raw.contains('明朝')) {
    return (script: CjkScript.japanese, style: CjkStyle.serif);
  }
  if (raw.contains('ゴシック')) {
    return (script: CjkScript.japanese, style: CjkStyle.sans);
  }
  if (raw.contains('宋体') || raw.contains('楷体') || raw.contains('仿宋')) {
    return (script: CjkScript.simplifiedChinese, style: CjkStyle.serif);
  }
  if (raw.contains('黑体') || raw.contains('雅黑')) {
    return (script: CjkScript.simplifiedChinese, style: CjkStyle.sans);
  }
  if (raw.contains('細明') || raw.contains('新細明') || raw.contains('標楷')) {
    return (script: CjkScript.traditionalChinese, style: CjkStyle.serif);
  }
  if (raw.contains('正黑')) {
    return (script: CjkScript.traditionalChinese, style: CjkStyle.sans);
  }
  if (raw.contains('바탕') || raw.contains('궁서') || raw.contains('명조')) {
    return (script: CjkScript.korean, style: CjkStyle.serif);
  }
  if (raw.contains('굴림') || raw.contains('돋움') || raw.contains('고딕')) {
    return (script: CjkScript.korean, style: CjkStyle.sans);
  }
  for (final entry in _knownFaces.entries) {
    if (face.startsWith(entry.key)) return entry.value;
  }
  return null;
}

const _jaSerif = (script: CjkScript.japanese, style: CjkStyle.serif);
const _jaSans = (script: CjkScript.japanese, style: CjkStyle.sans);
const _scSerif = (script: CjkScript.simplifiedChinese, style: CjkStyle.serif);
const _scSans = (script: CjkScript.simplifiedChinese, style: CjkStyle.sans);
const _tcSerif = (script: CjkScript.traditionalChinese, style: CjkStyle.serif);
const _tcSans = (script: CjkScript.traditionalChinese, style: CjkStyle.sans);
const _koSerif = (script: CjkScript.korean, style: CjkStyle.serif);
const _koSans = (script: CjkScript.korean, style: CjkStyle.sans);

/// Normalized face-name prefixes of common non-embedded CJK fonts.
const Map<String, CjkFontRequest> _knownFaces = {
  // Japanese
  'heiseimin': _jaSerif,
  'heiseikakugo': _jaSans,
  'msmincho': _jaSerif,
  'mspmincho': _jaSerif,
  'msgothic': _jaSans,
  'mspgothic': _jaSans,
  'msuigothic': _jaSans,
  'yumincho': _jaSerif,
  'yugothic': _jaSans,
  'yugoth': _jaSans,
  'meiryo': _jaSans,
  'kozmin': _jaSerif,
  'kozgo': _jaSans,
  'ryumin': _jaSerif,
  'gothicbbb': _jaSans,
  'gothicmb101': _jaSans,
  'midashigo': _jaSans,
  'futogo': _jaSans,
  'hiramin': _jaSerif,
  'hirakaku': _jaSans,
  'hiraginomincho': _jaSerif,
  'hiraginokaku': _jaSans,
  'hiraginosans': _jaSans,
  'ipamincho': _jaSerif,
  'ipaexmincho': _jaSerif,
  'ipagothic': _jaSans,
  'ipaexgothic': _jaSans,
  'ipamin': _jaSerif,
  'ipagot': _jaSans,
  'takaomincho': _jaSerif,
  'takaogothic': _jaSans,
  'notoserifjp': _jaSerif,
  'notosansjp': _jaSans,
  'notoserifcjkjp': _jaSerif,
  'notosanscjkjp': _jaSans,
  'sourcehanserifjp': _jaSerif,
  'sourcehansansjp': _jaSans,
  'bizudmincho': _jaSerif,
  'bizudgothic': _jaSans,
  'bizudpmincho': _jaSerif,
  'bizudpgothic': _jaSans,
  'haranoajimincho': _jaSerif,
  'haranoaji': _jaSans,
  // Simplified Chinese
  'stsong': _scSerif,
  'stfangsong': _scSerif,
  'stkaiti': _scSerif,
  'stheiti': _scSans,
  'stxihei': _scSans,
  'simsun': _scSerif,
  'nsimsun': _scSerif,
  'simhei': _scSans,
  'simkai': _scSerif,
  'kaiti': _scSerif,
  'fangsong': _scSerif,
  'microsoftyahei': _scSans,
  'dengxian': _scSans,
  'adobesongstd': _scSerif, 'adobeheitistd': _scSans, 'adobekaitistd': _scSerif,
  'adobefangsongstd': _scSerif,
  'songti': _scSerif,
  'heiti': _scSans,
  'pingfangsc': _scSans,
  'notoserifsc': _scSerif,
  'notosanssc': _scSans,
  'notoserifcjksc': _scSerif,
  'notosanscjksc': _scSans,
  'sourcehanserifsc': _scSerif,
  'sourcehansanssc': _scSans,
  'fzshusong': _scSerif,
  'fzhei': _scSans,
  // Traditional Chinese
  'msung': _tcSerif, 'mhei': _tcSans, 'mingliu': _tcSerif, 'pmingliu': _tcSerif,
  'mingliuhkscs': _tcSerif, 'dfkaisb': _tcSerif, 'microsoftjhenghei': _tcSans,
  'adobemingstd': _tcSerif,
  'pingfangtc': _tcSans,
  'pingfanghk': _tcSans,
  'notoseriftc': _tcSerif,
  'notosanstc': _tcSans, 'notoserifcjktc': _tcSerif, 'notosanscjktc': _tcSans,
  'sourcehanseriftc': _tcSerif, 'sourcehansanstc': _tcSans,
  // Korean
  'hysmyeongjo': _koSerif,
  'hymyeongjo': _koSerif,
  'hygothic': _koSans,
  'hygoth': _koSans,
  'batang': _koSerif, 'gungsuh': _koSerif, 'gulim': _koSans, 'dotum': _koSans,
  'malgungothic': _koSans, 'nanummyeongjo': _koSerif, 'nanumgothic': _koSans,
  'nanumbarungothic': _koSans,
  'adobemyungjostd': _koSerif,
  'applesdgothicneo': _koSans,
  'applemyungjo': _koSerif, 'notoserifkr': _koSerif, 'notosanskr': _koSans,
  'notoserifcjkkr': _koSerif,
  'notosanscjkkr': _koSans,
  'sourcehanserifk': _koSerif,
  'sourcehansansk': _koSans,
};

/// Picks an existing Android system font file for [request].
///
/// Android ships CJK glyphs in Noto CJK collections (Android 7+) or in
/// DroidSansFallback on older or vendor builds. The files are registered in
/// place; nothing is copied.
String? pickAndroidCjkFontFile(
  CjkFontRequest request,
  bool Function(String path) exists,
) {
  const dirs = ['/system/fonts', '/product/fonts'];
  final names = [
    if (request.style == CjkStyle.serif) 'NotoSerifCJK-Regular.ttc',
    'NotoSansCJK-Regular.ttc',
    ...switch (request.script) {
      CjkScript.japanese => [
        'NotoSansCJKjp-Regular.otf',
        'NotoSansJP-Regular.otf',
      ],
      CjkScript.simplifiedChinese => [
        'NotoSansCJKsc-Regular.otf',
        'NotoSansSC-Regular.otf',
      ],
      CjkScript.traditionalChinese => [
        'NotoSansCJKtc-Regular.otf',
        'NotoSansTC-Regular.otf',
      ],
      CjkScript.korean => [
        'NotoSansCJKkr-Regular.otf',
        'NotoSansKR-Regular.otf',
      ],
    },
    'NotoSansCJK-Medium.ttc',
    'DroidSansFallbackFull.ttf',
    'DroidSansFallback.ttf',
  ];
  for (final name in names) {
    for (final dir in dirs) {
      final path = '$dir/$name';
      if (exists(path)) return path;
    }
  }
  return null;
}

/// iOS system font PostScript names per request, most suitable first.
List<String> iosCjkFontNames(CjkFontRequest request) => switch ((
  request.script,
  request.style,
)) {
  (CjkScript.japanese, CjkStyle.serif) => ['HiraMinProN-W3', 'HiraginoSans-W3'],
  (CjkScript.japanese, CjkStyle.sans) => ['HiraginoSans-W3', 'HiraMinProN-W3'],
  (CjkScript.simplifiedChinese, _) => [
    'PingFangSC-Regular',
    'STHeitiSC-Light',
    'HiraginoSansGB-W3',
  ],
  (CjkScript.traditionalChinese, _) => [
    'PingFangTC-Regular',
    'STHeitiTC-Light',
    'HiraginoSans-W3',
  ],
  (CjkScript.korean, _) => ['AppleSDGothicNeo-Regular'],
};

class AndroidCjkFontResolver implements PdfFontResolver {
  AndroidCjkFontResolver({bool Function(String path)? exists})
    : _exists = exists ?? _fileExists;

  final bool Function(String path) _exists;

  static bool _fileExists(String path) => File(path).existsSync();

  @override
  PdfFontResolution? resolve(
    PdfFontQuery query,
    PdfFontResolveContext context,
  ) {
    final request = classifyCjkFont(query);
    _logOnce(
      'Missing font ${query.face} (charset ${query.charset.name}) -> ${request ?? 'left to PDFium'}',
    );
    if (request == null) return null;
    final path = pickAndroidCjkFontFile(request, _exists);
    if (path != null) _logOnce('Substituting $path for ${query.face}');
    if (path == null) {
      _logOnce('No CJK system font found for ${query.face}');
      return null;
    }
    return PdfFontResolution.localFontFile(
      fontFilePath: path,
      targetFace: query.face,
    );
  }
}

/// Resolves CJK fonts on iOS through CoreText (see AppDelegate.swift).
///
/// A readable system font file is registered in place; otherwise CoreText
/// rebuilds the face from its tables and pdfrx caches the bytes.
class IosCjkFontResolver implements PdfFontResolver {
  IosCjkFontResolver({MethodChannel? channel})
    : _channel = channel ?? const MethodChannel('pdfnoapp/system_fonts');

  final MethodChannel _channel;

  @override
  Future<PdfFontResolution?> resolve(
    PdfFontQuery query,
    PdfFontResolveContext context,
  ) async {
    final request = classifyCjkFont(query);
    if (request == null) return null;
    for (final name in iosCjkFontNames(request)) {
      try {
        final path = await _channel.invokeMethod<String>('fontFile', {
          'name': name,
        });
        if (path != null && _readable(path)) {
          return PdfFontResolution.localFontFile(
            fontFilePath: path,
            targetFace: query.face,
            resolvedFace: name,
          );
        }
        final available =
            await _channel.invokeMethod<bool>('hasFont', {'name': name}) ??
            false;
        if (!available) {
          final info = await _channel.invokeMethod<String>('fontInfo', {
            'name': name,
          });
          _logOnce('System font $name not usable: $info');
          continue;
        }
        return PdfFontResolution(
          targetFace: query.face,
          resolvedFace: name,
          source: Uri(scheme: 'coretext', path: name),
          loadData: ({onProgress}) async {
            final data = await _channel.invokeMethod<Uint8List>('fontData', {
              'name': name,
            });
            if (data == null || data.isEmpty) {
              throw StateError('CoreText returned no data for $name');
            }
            return data;
          },
        );
      } on PlatformException catch (error) {
        _logOnce('System font $name unavailable: ${error.message}');
      } on MissingPluginException {
        return null;
      }
    }
    _logOnce('No CJK system font found for ${query.face}');
    return null;
  }

  static bool _readable(String path) {
    try {
      final file = File(path).openSync();
      file.closeSync();
      return true;
    } on FileSystemException {
      return false;
    }
  }
}

final _logged = <String>{};

void _logOnce(String message) {
  if (_logged.add(message)) debugPrint('[fonts] $message');
}

PdfFontManager? _manager;

/// The one font manager shared by every PDF view and render in the app.
PdfFontManager get appPdfFontManager => _manager ??= _createManager();

PdfFontManager _createManager() {
  if (kIsWeb) return PdfFontManager(resolvers: const []);
  if (Platform.isAndroid) {
    return PdfFontManager(resolvers: [AndroidCjkFontResolver()]);
  }
  if (Platform.isIOS) return PdfFontManager(resolvers: [IosCjkFontResolver()]);
  return PdfFontManager.platform();
}

/// Lets fonts missing while [document] renders be registered for later opens.
///
/// pdfrx documents never refresh themselves, so renders already done keep their
/// missing glyphs; documents opened afterwards get the fonts. The subscription
/// ends with the document.
PdfFontManagerAssociation attachPdfFonts(PdfDocument document) =>
    document.associateFontManager(
      appPdfFontManager,
      onLoadComplete: (result) {
        for (final font in result.loaded) {
          _logOnce('Registered ${font.targetFace} from ${font.source}');
        }
        for (final failure in result.failed) {
          _logOnce(
            'Font load failed for ${failure.query.face}: ${failure.error}',
          );
        }
      },
    );

/// [PdfDocument.openFile] for previews and renders outside [PdfViewer].
Future<PdfDocument> openPdfWithFonts(
  String path, {
  bool useProgressiveLoading = false,
}) async {
  final document = await PdfDocument.openFile(
    path,
    useProgressiveLoading: useProgressiveLoading,
  );
  attachPdfFonts(document);
  return document;
}
