import 'package:flutter/widgets.dart';

class AdsConsentResult {
  const AdsConsentResult({
    required this.canRequestAds,
    required this.privacyOptionsRequired,
  });

  final bool canRequestAds;
  final bool privacyOptionsRequired;
}

abstract interface class LoadedAdBanner {
  int get width;
  int get height;
  Widget get widget;
  void dispose();
}

abstract interface class AdsGateway {
  Future<AdsConsentResult> requestConsent();
  Future<AdsConsentResult> showPrivacyOptions();
  Future<void> initialize();
  void cancelBannerRequests();
  Future<int?> getAnchoredAdaptiveBannerHeight(int width);
  Future<LoadedAdBanner?> loadAdaptiveBanner(int width);
}
