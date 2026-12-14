import 'package:flutter/widgets.dart';

/// Matches device preferences against available translations in order.
Locale resolveAppLocale(
  List<Locale>? preferredLocales,
  Iterable<Locale> supportedLocales,
) {
  for (final preferred in preferredLocales ?? const <Locale>[]) {
    if (supportedLocales.contains(preferred)) return preferred;
    for (final supported in supportedLocales) {
      if (supported.languageCode == preferred.languageCode) return supported;
    }
  }
  return const Locale('en');
}
