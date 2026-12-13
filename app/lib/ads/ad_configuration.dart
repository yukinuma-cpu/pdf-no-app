import 'package:flutter/foundation.dart';

abstract final class AdsConfiguration {
  // Google sample IDs only. The owner must replace these before production.
  static const androidTestApplicationId =
      'ca-app-pub-3940256099942544~3347511713';
  static const iosTestApplicationId = 'ca-app-pub-3940256099942544~1458002511';
  static const androidTestBannerId = 'ca-app-pub-3940256099942544/6300978111';
  static const iosTestBannerId = 'ca-app-pub-3940256099942544/2934735716';

  static String get testBannerId => switch (defaultTargetPlatform) {
    TargetPlatform.android => androidTestBannerId,
    TargetPlatform.iOS => iosTestBannerId,
    _ => throw UnsupportedError('Ads are supported only on Android and iOS.'),
  };
}
