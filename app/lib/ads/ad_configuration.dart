import 'package:flutter/foundation.dart';

abstract final class AdsConfiguration {
  // Google sample IDs for builds without production configuration.
  static const androidTestApplicationId =
      'ca-app-pub-3940256099942544~3347511713';
  static const iosTestApplicationId = 'ca-app-pub-3940256099942544~1458002511';
  static const androidTestBannerId = 'ca-app-pub-3940256099942544/6300978111';
  static const iosTestBannerId = 'ca-app-pub-3940256099942544/2934735716';

  static String get bannerId => bannerIdFor(defaultTargetPlatform);

  static String bannerIdFor(
    TargetPlatform platform, {
    String android = const String.fromEnvironment('ANDROID_ADMOB_BANNER_ID'),
    String ios = const String.fromEnvironment('IOS_ADMOB_BANNER_ID'),
  }) => switch (platform) {
    TargetPlatform.android when android.isNotEmpty => android,
    TargetPlatform.iOS when ios.isNotEmpty => ios,
    TargetPlatform.android => androidTestBannerId,
    TargetPlatform.iOS => iosTestBannerId,
    _ => throw UnsupportedError('Ads are supported only on Android and iOS.'),
  };
}
