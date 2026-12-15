import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:in_app_purchase/in_app_purchase.dart' as iap;
import 'package:in_app_purchase_android/billing_client_wrappers.dart'
    show BillingResponse, BillingResultWrapper, PurchaseStateWrapper;
import 'package:in_app_purchase_android/in_app_purchase_android.dart'
    show
        kConsumptionFailedErrorCode,
        GooglePlayPurchaseDetails,
        InAppPurchaseAndroidPlatformAddition;

// App Store Connect uses tip_* and Google Play Console uses support_*.
// Both stores use remove_ads for ad removal.
abstract final class PurchaseProductIds {
  static const removeAds = 'remove_ads';
  static String get supportSmall => defaultTargetPlatform == TargetPlatform.iOS
      ? 'tip_small'
      : 'support_small';
  static String get supportMedium => defaultTargetPlatform == TargetPlatform.iOS
      ? 'tip_medium'
      : 'support_medium';
  static String get supportLarge => defaultTargetPlatform == TargetPlatform.iOS
      ? 'tip_large'
      : 'support_large';

  static Set<String> get all => {removeAds, ...support};

  static List<String> get support => [
    supportSmall,
    supportMedium,
    supportLarge,
  ];
}

enum StorePurchaseStatus { purchased, restored, pending, canceled, error }

class StoreProduct {
  const StoreProduct({
    required this.id,
    required this.title,
    required this.price,
  });

  final String id;
  final String title;
  final String price;
}

class StorePurchaseUpdate {
  const StorePurchaseUpdate({
    required this.productId,
    required this.status,
    required this.transactionKey,
    required this.pendingCompletePurchase,
    this.persistentTransactionId,
    this.autoConsumeFailed = false,
    this.errorMessage,
  });

  final String productId;
  final StorePurchaseStatus status;
  final String transactionKey;
  final String? persistentTransactionId;
  final bool pendingCompletePurchase;
  final bool autoConsumeFailed;
  final String? errorMessage;
}

class StoreProductQuery {
  const StoreProductQuery({
    required this.available,
    this.products = const {},
    this.errorMessage,
  });

  final bool available;
  final Map<String, StoreProduct> products;
  final String? errorMessage;
}

/// The ad-removal entitlement as the store currently reports it.
///
/// Only [revoked] may take a local entitlement away: it means the store
/// positively reported a refund or revocation. Offline, network or
/// verification failures are [unknown]. A successful empty query is [notFound].
enum AdRemovalEntitlement { owned, revoked, notFound, unknown }

enum TipVerification { verified, revoked, missing }

class StoreRestoreResult {
  const StoreRestoreResult.success() : succeeded = true, canceled = false;
  const StoreRestoreResult.failure() : succeeded = false, canceled = false;
  const StoreRestoreResult.canceled() : succeeded = false, canceled = true;

  final bool succeeded;
  final bool canceled;
}

abstract interface class PurchaseGateway {
  Stream<StorePurchaseUpdate> get purchaseUpdates;

  Future<StoreProductQuery> queryProducts(Set<String> productIds);

  Future<bool> buy({required String productId, required bool consumable});

  Future<StoreRestoreResult> restorePurchases();

  /// iOS: the state of this exact unfinished StoreKit transaction (tips and
  /// ad removal). Unverified transactions report [TipVerification.missing].
  Future<TipVerification> verifyTip(StorePurchaseUpdate purchase);

  Future<void> completePurchase(StorePurchaseUpdate purchase);

  /// Consumes a paid consumable that an earlier run never consumed (Google
  /// Play only: a pending support payment that completed after a restart, or
  /// a failed automatic consumption). Until consumed, Play reports the item
  /// as owned and the same support product cannot be bought again.
  Future<void> consumePurchase(StorePurchaseUpdate purchase);

  /// Whether [restorePurchases] silently reports every owned item before it
  /// completes (Google Play's purchase query). Only then may a restore that
  /// finds no ad removal revoke it (refund), and only then is it safe to run
  /// at launch. StoreKit's restore can ask for the Apple ID password and its
  /// results may arrive after the call completes, so on iOS restoring is
  /// user-initiated and never revokes.
  bool get restoreListsAllOwned;

  /// Checks the ad-removal entitlement without any sign-in prompt. Used where
  /// [restoreListsAllOwned] is false (iOS, StoreKit 2).
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement();
}

class StorePurchaseGateway implements PurchaseGateway {
  StorePurchaseGateway([iap.InAppPurchase? store])
    : _store = store ?? iap.InAppPurchase.instance;

  final iap.InAppPurchase _store;

  static const _entitlements = MethodChannel('pdfnoapp/entitlements');

  @override
  bool get restoreListsAllOwned =>
      defaultTargetPlatform == TargetPlatform.android;

  @override
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() async {
    if (defaultTargetPlatform != TargetPlatform.iOS) {
      return AdRemovalEntitlement.unknown;
    }
    try {
      final summary = await _entitlements.invokeMapMethod<String, bool>(
        'productTransactions',
        {'productId': PurchaseProductIds.removeAds},
      );
      return adRemovalEntitlementFromSummary(summary);
    } catch (error) {
      debugPrint('entitlement check failed: $error');
      return AdRemovalEntitlement.unknown;
    }
  }

  final _products = <String, iap.ProductDetails>{};
  final _pendingCompletion = <String, iap.PurchaseDetails>{};
  final _playPurchases = <String, GooglePlayPurchaseDetails>{};
  var _unknownTransactionNumber = 0;

  @override
  Stream<StorePurchaseUpdate> get purchaseUpdates =>
      _store.purchaseStream.expand((updates) => updates.map(_mapPurchase));

  StorePurchaseUpdate _mapPurchase(iap.PurchaseDetails purchase) {
    final transactionId = purchase.purchaseID?.trim();
    final date = purchase.transactionDate;
    final persistentId = transactionId != null && transactionId.isNotEmpty
        ? 'purchase:$transactionId'
        : date == null
        ? null
        : 'date:${purchase.productID}:$date';
    final key = persistentId ?? 'unknown:${_unknownTransactionNumber++}';
    // Google Play's purchase query reports every owned purchase as "restored",
    // including ones still awaiting payment (e.g. convenience-store payment).
    // Those grant nothing and must not be acknowledged until they are paid.
    final playPending = isPlayPendingPurchase(purchase);
    if (purchase is GooglePlayPurchaseDetails && !playPending) {
      _playPurchases[key] = purchase;
    }
    if (purchase.pendingCompletePurchase && !playPending) {
      _pendingCompletion[key] = purchase;
    }
    final autoConsumeFailed =
        purchase is GooglePlayPurchaseDetails &&
        purchase.billingClientPurchase.purchaseState ==
            PurchaseStateWrapper.purchased &&
        purchase.status == iap.PurchaseStatus.error &&
        purchase.error?.code == kConsumptionFailedErrorCode &&
        PurchaseProductIds.support.contains(purchase.productID);
    return StorePurchaseUpdate(
      autoConsumeFailed: autoConsumeFailed,
      productId: purchase.productID,
      status: playPending
          ? StorePurchaseStatus.pending
          : autoConsumeFailed
          ? StorePurchaseStatus.purchased
          : switch (purchase.status) {
              iap.PurchaseStatus.purchased => StorePurchaseStatus.purchased,
              iap.PurchaseStatus.restored => StorePurchaseStatus.restored,
              iap.PurchaseStatus.pending => StorePurchaseStatus.pending,
              iap.PurchaseStatus.canceled => StorePurchaseStatus.canceled,
              iap.PurchaseStatus.error => StorePurchaseStatus.error,
            },
      transactionKey: key,
      persistentTransactionId: persistentId,
      pendingCompletePurchase: purchase.pendingCompletePurchase && !playPending,
      errorMessage: purchase.error?.message,
    );
  }

  @override
  Future<StoreProductQuery> queryProducts(Set<String> productIds) async {
    if (!await _store.isAvailable()) {
      _products.clear();
      return const StoreProductQuery(available: false);
    }
    final response = await _store.queryProductDetails(productIds);
    _products
      ..clear()
      ..addEntries(
        response.productDetails.map((product) {
          return MapEntry(product.id, product);
        }),
      );
    return StoreProductQuery(
      available: true,
      products: {
        for (final product in response.productDetails)
          product.id: StoreProduct(
            id: product.id,
            title: product.title,
            price: product.price,
          ),
      },
      errorMessage: response.error?.message,
    );
  }

  @override
  Future<bool> buy({required String productId, required bool consumable}) {
    final product = _products[productId];
    if (product == null) {
      throw StateError('Product details are unavailable: $productId');
    }
    final parameter = iap.PurchaseParam(productDetails: product);
    return consumable
        ? _store.buyConsumable(
            purchaseParam: parameter,
            autoConsume: !restoreListsAllOwned,
          )
        : _store.buyNonConsumable(purchaseParam: parameter);
  }

  @override
  Future<StoreRestoreResult> restorePurchases() async {
    try {
      if (defaultTargetPlatform == TargetPlatform.iOS) {
        final synced = await _entitlements.invokeMethod<bool>('sync');
        return switch (synced) {
          true => const StoreRestoreResult.success(),
          false => const StoreRestoreResult.canceled(),
          null => const StoreRestoreResult.failure(),
        };
      }
      if (!await _store.isAvailable()) {
        return const StoreRestoreResult.failure();
      }
      await _store.restorePurchases();
      return const StoreRestoreResult.success();
    } catch (_) {
      return const StoreRestoreResult.failure();
    }
  }

  Future<T?> _tipTransaction<T>(
    String method,
    StorePurchaseUpdate purchase,
  ) async {
    final id = _pendingCompletion[purchase.transactionKey]?.purchaseID;
    if (id == null) return null;
    return _entitlements.invokeMethod<T>(method, {
      'productId': purchase.productId,
      'transactionId': id,
    });
  }

  @override
  Future<TipVerification> verifyTip(StorePurchaseUpdate purchase) async =>
      switch (await _tipTransaction<String>('verifyTip', purchase)) {
        'verified' => TipVerification.verified,
        'revoked' => TipVerification.revoked,
        _ => TipVerification.missing,
      };

  @override
  Future<void> completePurchase(StorePurchaseUpdate purchase) async {
    if (defaultTargetPlatform == TargetPlatform.iOS &&
        PurchaseProductIds.support.contains(purchase.productId) &&
        purchase.status == StorePurchaseStatus.purchased) {
      if (await _tipTransaction<bool>('finishTip', purchase) != true) {
        throw StateError('Verified tip is unavailable for completion');
      }
      _pendingCompletion.remove(purchase.transactionKey);
      return;
    }
    final details = _pendingCompletion[purchase.transactionKey];
    if (details == null) {
      throw StateError('Purchase completion details are unavailable');
    }
    final completion = _store.completePurchase(details);
    // The facade forwards Play's billing result as a Future<void>.
    if (completion is Future<BillingResultWrapper>) {
      final result = await completion;
      if (result.responseCode != BillingResponse.ok) {
        throw StateError('completePurchase failed: ${result.responseCode}');
      }
    } else {
      await completion;
    }
    _pendingCompletion.remove(purchase.transactionKey);
  }

  @override
  Future<void> consumePurchase(StorePurchaseUpdate purchase) async {
    final details = _playPurchases[purchase.transactionKey];
    if (details == null) {
      throw StateError('Only Google Play purchases can be consumed here');
    }
    final result = await _store
        .getPlatformAddition<InAppPurchaseAndroidPlatformAddition>()
        .consumePurchase(details);
    if (result.responseCode != BillingResponse.ok) {
      throw StateError('consumePurchase failed: ${result.responseCode}');
    }
    // Consuming also acknowledges the purchase.
    _pendingCompletion.remove(purchase.transactionKey);
    _playPurchases.remove(purchase.transactionKey);
  }
}

/// Maps the native StoreKit 2 summary to an entitlement. Revocation counts only
/// when the store reported it for a verified transaction and nothing active or
/// unverified remains: an unverified transaction might be the valid one.
@visibleForTesting
AdRemovalEntitlement adRemovalEntitlementFromSummary(
  Map<String, bool>? summary,
) {
  if (summary == null) return AdRemovalEntitlement.unknown;
  if (summary['active'] == true) return AdRemovalEntitlement.owned;
  if (summary['unverified'] == true) return AdRemovalEntitlement.unknown;
  if (summary['revoked'] == true) return AdRemovalEntitlement.revoked;
  if (summary['active'] == false &&
      summary['unverified'] == false &&
      summary['revoked'] == false) {
    return AdRemovalEntitlement.notFound;
  }
  return AdRemovalEntitlement.unknown;
}

/// Whether [purchase] is a Google Play purchase still awaiting payment. The
/// plugin reports such purchases as "restored" from the purchase query.
@visibleForTesting
bool isPlayPendingPurchase(iap.PurchaseDetails purchase) =>
    purchase is GooglePlayPurchaseDetails &&
    purchase.billingClientPurchase.purchaseState ==
        PurchaseStateWrapper.pending;
