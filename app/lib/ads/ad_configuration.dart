import 'package:flutter/foundation.dart';

abstract final class AdsConfiguration {
  // Google sample IDs for builds without production configuration. They
  // fold to '' at compile time in release builds, so a release binary never
  // contains them (release-candidate checks this).
  static const androidTestApplicationId = kReleaseMode
      ? ''
      : 'ca-app-pub-3940256099942544~3347511713';
  static const iosTestApplicationId = kReleaseMode
      ? ''
      : 'ca-app-pub-3940256099942544~1458002511';
  static const androidTestBannerId = kReleaseMode
      ? ''
      : 'ca-app-pub-3940256099942544/6300978111';
  static const iosTestBannerId = kReleaseMode
      ? ''
      : 'ca-app-pub-3940256099942544/2934735716';

  static String get bannerId => bannerIdFor(defaultTargetPlatform);

  static String bannerIdFor(
    TargetPlatform platform, {
    String android = const String.fromEnvironment('ANDROID_ADMOB_BANNER_ID'),
    String ios = const String.fromEnvironment('IOS_ADMOB_BANNER_ID'),
    // Release builds never fall back to Google's sample units: without a
    // production ID they request no banner at all.
    bool allowTestIds = !kReleaseMode,
  }) => switch (platform) {
    TargetPlatform.android when android.isNotEmpty => android,
    TargetPlatform.iOS when ios.isNotEmpty => ios,
    TargetPlatform.android || TargetPlatform.iOS when !allowTestIds => '',
    TargetPlatform.android => androidTestBannerId,
    TargetPlatform.iOS => iosTestBannerId,
    _ => throw UnsupportedError('Ads are supported only on Android and iOS.'),
  };
}
