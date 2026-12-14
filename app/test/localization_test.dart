import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/l10n/locale_resolution.dart';

void main() {
  test('resolves supported device languages and falls back to English', () {
    const en = Locale('en');
    const ja = Locale('ja');
    const supported = AppLocalizations.supportedLocales;
    expect(resolveAppLocale(null, supported), en);
    expect(resolveAppLocale([], supported), en);
    for (final locale in [ja, const Locale('ja', 'JP')]) {
      expect(resolveAppLocale([locale], supported), ja);
    }
    for (final locale in [
      const Locale('en', 'US'),
      const Locale('en', 'GB'),
      const Locale('fr', 'FR'),
      const Locale.fromSubtags(
        languageCode: 'zh',
        scriptCode: 'Hans',
        countryCode: 'CN',
      ),
    ]) {
      expect(resolveAppLocale([locale], supported), en);
    }
    expect(resolveAppLocale([const Locale('fr', 'FR'), ja], supported), ja);
  });

  test('accepts new languages and prefers an exact locale when available', () {
    const fr = Locale('fr');
    const ca = Locale('fr', 'CA');
    const supported = [Locale('en'), Locale('ja'), fr, ca];
    expect(resolveAppLocale([ca], supported), ca);
    expect(resolveAppLocale([const Locale('fr', 'FR')], supported), fr);
  });

  test('Japanese and English ARB messages declare the same placeholders', () {
    Map<String, dynamic> readArb(String locale) {
      final file = File('lib/l10n/app_$locale.arb');
      return jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    }

    final ja = readArb('ja');
    final en = readArb('en');
    final keys = ja.keys.where((key) => !key.startsWith('@')).toSet();
    expect(en.keys.where((key) => !key.startsWith('@')).toSet(), keys);
    for (final key in keys) {
      final jaMeta = ja['@$key'] as Map<String, dynamic>?;
      final enMeta = en['@$key'] as Map<String, dynamic>?;
      expect(enMeta?['placeholders'], jaMeta?['placeholders'], reason: key);
    }
  });
}
