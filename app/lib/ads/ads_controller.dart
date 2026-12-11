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
  bool _sdkInitialized = false;

  Future<bool> prepare() {
    if (purchases.adsRemoved.value) return Future.value(false);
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
    final consent = await gateway.requestConsent();
    privacyOptionsRequired.value = consent.privacyOptionsRequired;
    canRequestAds.value = consent.canRequestAds && !purchases.adsRemoved.value;
    if (!canRequestAds.value) return false;
    await _initializeIfNeeded();
    if (purchases.adsRemoved.value) return false;
    adsReady.value = true;
    return true;
  }

  Future<void> showPrivacyOptions() async {
    if (purchases.adsRemoved.value || !privacyOptionsRequired.value) return;
    adsReady.value = false;
    gateway.cancelBannerRequests();
    final consent = await gateway.showPrivacyOptions();
    privacyOptionsRequired.value = consent.privacyOptionsRequired;
    canRequestAds.value = consent.canRequestAds && !purchases.adsRemoved.value;
    if (!canRequestAds.value) {
      adsReady.value = false;
      gateway.cancelBannerRequests();
      return;
    }
    await _initializeIfNeeded();
    if (!purchases.adsRemoved.value) adsReady.value = true;
  }

  Future<void> _initializeIfNeeded() async {
    if (_sdkInitialized || purchases.adsRemoved.value) return;
    await gateway.initialize();
    _sdkInitialized = true;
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
    purchases.adsRemoved.removeListener(_onPurchaseChanged);
    adsReady.dispose();
    canRequestAds.dispose();
    privacyOptionsRequired.dispose();
  }
}
