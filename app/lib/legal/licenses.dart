import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// アプリ本体（Apache-2.0）と、Flutter の自動収集に含まれないサードパーティ
/// （Rust クレート・PDFium・同梱フォント・Android SDK）のライセンスを登録する。
/// 生成ファイルの出典は tool/gen_third_party_licenses.py（NOTICE 参照）。
void registerAppLicenses({AssetBundle? bundle}) {
  final assets = bundle ?? rootBundle;
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'PDFのアプリ',
    ], await assets.loadString('assets/licenses/LICENSE.txt'));
    yield LicenseEntryWithLineBreaks(const [
      'PDFのアプリ',
    ], await assets.loadString('assets/licenses/NOTICE.txt'));
    for (final file in const ['rust.txt', 'pdfium.txt']) {
      final text = await assets.loadString('assets/licenses/$file');
      for (final entry in splitLicenseBundle(text)) {
        yield entry;
      }
    }
    yield LicenseEntryWithLineBreaks(const [
      'com.google.android.gms:play-services-mlkit-document-scanner:16.0.0',
      'com.google.android.gms:play-services-mlkit-text-recognition-japanese:16.0.2',
    ], await assets.loadString('assets/licenses/android_ml_kit.txt'));
  });
}

/// 生成ファイルの区切り（= の行）ごとに、先頭行をパッケージ名として分割する。
Iterable<LicenseEntry> splitLicenseBundle(String text) sync* {
  final sections = text.split(RegExp(r'\n={20,}\n'));
  for (final section in sections) {
    final trimmed = section.trim();
    if (trimmed.isEmpty) continue;
    final newline = trimmed.indexOf('\n');
    final name = newline < 0 ? trimmed : trimmed.substring(0, newline).trim();
    final body = newline < 0 ? '' : trimmed.substring(newline + 1).trim();
    yield LicenseEntryWithLineBreaks([name], body);
  }
}
