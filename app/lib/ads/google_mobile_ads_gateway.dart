import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';

import 'ad_configuration.dart';
import 'ad_gateway.dart';

class GoogleMobileAdsGateway implements AdsGateway {
  final _pendingBanners = <BannerAd, Completer<LoadedAdBanner?>>{};
  var _bannerRequestGeneration = 0;

  @override
  Future<AdsConsentResult> requestConsent() async {
    final information = ConsentInformation.instance;
    final updated = Completer<void>();
    information.requestConsentInfoUpdate(
      ConsentRequestParameters(),
      () => updated.complete(),
      (error) => updated.completeError(
        StateError('UMP consent update failed: ${error.message}'),
      ),
    );
    await updated.future;

    String? formError;
    await ConsentForm.loadAndShowConsentFormIfRequired((error) {
      formError = error?.message;
    });
    if (formError case final message?) {
      throw StateError('UMP consent form failed: $message');
    }
    return AdsConsentResult(
      canRequestAds: await information.canRequestAds(),
      privacyOptionsRequired:
          await information.getPrivacyOptionsRequirementStatus() ==
          PrivacyOptionsRequirementStatus.required,
    );
  }

  @override
  Future<AdsConsentResult> showPrivacyOptions() async {
    String? formError;
    await ConsentForm.showPrivacyOptionsForm((error) {
      formError = error?.message;
    });
    if (formError case final message?) {
      throw StateError('UMP privacy options failed: $message');
    }
    final information = ConsentInformation.instance;
    return AdsConsentResult(
      canRequestAds: await information.canRequestAds(),
      privacyOptionsRequired:
          await information.getPrivacyOptionsRequirementStatus() ==
          PrivacyOptionsRequirementStatus.required,
    );
  }

  @override
  Future<void> initialize() async {
    await MobileAds.instance.initialize();
  }

  @override
  void cancelBannerRequests() {
    _bannerRequestGeneration++;
    for (final entry in _pendingBanners.entries.toList()) {
      _pendingBanners.remove(entry.key);
      unawaited(entry.key.dispose());
      if (!entry.value.isCompleted) entry.value.complete(null);
    }
  }

  @override
  Future<int?> getAnchoredAdaptiveBannerHeight(int width) async {
    // The owner-selected API is deprecated but required for current-orientation sizing.
    // ignore: deprecated_member_use
    final size = await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(
      width,
    );
    return size?.height;
  }

  @override
  Future<LoadedAdBanner?> loadAdaptiveBanner(int width) async {
    final generation = _bannerRequestGeneration;
    // ignore: deprecated_member_use
    final size = await AdSize.getCurrentOrientationAnchoredAdaptiveBannerAdSize(
      width,
    );
    if (size == null || generation != _bannerRequestGeneration) return null;

    final loaded = Completer<LoadedAdBanner?>();
    late final BannerAd banner;
    banner = BannerAd(
      adUnitId: AdsConfiguration.testBannerId,
      size: size,
      request: const AdRequest(nonPersonalizedAds: true),
      listener: BannerAdListener(
        onAdLoaded: (_) {
          _pendingBanners.remove(banner);
          if (loaded.isCompleted) {
            unawaited(banner.dispose());
          } else {
            loaded.complete(_GoogleMobileBanner(banner));
          }
        },
        onAdFailedToLoad: (ad, error) {
          _pendingBanners.remove(banner);
          debugPrint('banner load failed: $error');
          unawaited(ad.dispose());
          if (!loaded.isCompleted) loaded.complete(null);
        },
      ),
    );
    _pendingBanners[banner] = loaded;
    try {
      await banner.load();
    } catch (_) {
      _pendingBanners.remove(banner);
      unawaited(banner.dispose());
      rethrow;
    }
    return loaded.future;
  }
}

class _GoogleMobileBanner implements LoadedAdBanner {
  _GoogleMobileBanner(this._banner);

  final BannerAd _banner;

  @override
  int get width => _banner.size.width;

  @override
  int get height => _banner.size.height;

  @override
  Widget get widget => AdWidget(ad: _banner);

  @override
  void dispose() {
    unawaited(_banner.dispose());
  }
}
