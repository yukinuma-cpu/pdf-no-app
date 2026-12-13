import 'package:flutter/foundation.dart';

import '../purchase/purchase_controller.dart';
import 'ad_gateway.dart';

class AdsController {
  AdsController({required this.purchases, required this.gateway}) {
    purchases.adsRemoved.addListener(_onPurchaseChanged);
  }

  final PurchaseController purchases;
  final AdsGateway gateway;
  final ValueNotifier<bool> adsReady = ValueNotifier(false);
  final ValueNotifier<bool> canRequestAds = ValueNotifier(false);
  final ValueNotifier<bool> privacyOptionsRequired = ValueNotifier(false);
  Future<bool>? _preparing;
  bool _disposed = false;

  Future<bool> prepare() {
    final pending = _preparing;
    if (pending != null) return pending;
    late final Future<bool> preparation;
    preparation = _prepare().whenComplete(() {
      if (identical(_preparing, preparation)) _preparing = null;
    });
    _preparing = preparation;
    return preparation;
  }

  Future<bool> _prepare() async {
    await purchases.purchaseSettingsReady;
    if (_disposed || purchases.adsRemoved.value) return false;
    final consent = await gateway.requestConsent();
    if (_disposed || purchases.adsRemoved.value) return false;
    privacyOptionsRequired.value = consent.privacyOptionsRequired;
    canRequestAds.value = consent.canRequestAds && !purchases.adsRemoved.value;
    if (!canRequestAds.value) return false;
    adsReady.value = true;
    return true;
  }

  Future<void> showPrivacyOptions() async {
    if (purchases.adsRemoved.value || !privacyOptionsRequired.value) return;
    adsReady.value = false;
    gateway.cancelBannerRequests();
    final consent = await gateway.showPrivacyOptions();
    if (_disposed || purchases.adsRemoved.value) return;
    privacyOptionsRequired.value = consent.privacyOptionsRequired;
    canRequestAds.value = consent.canRequestAds && !purchases.adsRemoved.value;
    if (!canRequestAds.value) {
      adsReady.value = false;
      gateway.cancelBannerRequests();
      return;
    }
    adsReady.value = true;
  }

  Future<LoadedAdBanner?> loadAdaptiveBanner(int width) async {
    if (width <= 0 || !adsReady.value || purchases.adsRemoved.value) {
      return null;
    }
    return gateway.loadAdaptiveBanner(width);
  }

  Future<int?> getAnchoredAdaptiveBannerHeight(int width) {
    if (width <= 0 || !canRequestAds.value || purchases.adsRemoved.value) {
      return Future.value(null);
    }
    return gateway.getAnchoredAdaptiveBannerHeight(width);
  }

  void _onPurchaseChanged() {
    if (purchases.adsRemoved.value) {
      adsReady.value = false;
      canRequestAds.value = false;
      gateway.cancelBannerRequests();
    }
  }

  void dispose() {
    _disposed = true;
    gateway.cancelBannerRequests();
    purchases.adsRemoved.removeListener(_onPurchaseChanged);
    adsReady.dispose();
    canRequestAds.dispose();
    privacyOptionsRequired.dispose();
  }
}
