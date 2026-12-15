import 'dart:async';

import 'package:flutter/foundation.dart';

import '../home/settings_store.dart';
import 'purchase_gateway.dart';

enum PurchaseMessages {
  unavailable,
  missingProduct,
  queryFailed,
  purchaseFailed,
  restoreFailed,
  settingsLoadFailed,
  adRemovalRevoked,
  restoreRequired,
  loadingPrices,
  purchaseUnavailable,
  connectingToStore,
  purchaseLaunchFailed,
  checkingPurchases,
  restoreCanceled,
  adRemovalActive,
  noAdRemovalToRestore,
  settingsSaveFailed,
  pending,
  canceled,
  tipsCannotBeRestored,
  tipRestoreUnsupported,
  adRemovalSaveFailed,
  purchaseSaveFailed,
  adRemovalRestored,
  adRemovalEnabled,
  thankYou,
}

class PurchaseController extends ChangeNotifier {
  PurchaseController({required this.gateway, required this.settings}) {
    _adsRemoved = ValueNotifier(true);
  }

  final PurchaseGateway gateway;
  final SettingsStore settings;
  late final ValueNotifier<bool> _adsRemoved;
  ValueListenable<bool> get adsRemoved => _adsRemoved;
  bool get isAdRemovalPurchased => _settingsLoaded && _adsRemoved.value;

  final Map<String, StoreProduct> _products = {};
  StoreProduct? product(String id) => _products[id];
  bool _productsAvailable = false;
  bool _productQueryFailed = false;
  bool _loadingProducts = true;
  bool get loadingProducts => _loadingProducts;
  bool _settingsLoaded = false;
  bool _restoreInProgress = false;
  bool _silentOwnedQuery = false;
  bool _restoreSawAds = false;
  bool _restoreFailed = false;
  bool _reconcileBeforePurchase = false;
  bool _disposed = false;
  PurchaseMessages? _message;
  PurchaseMessages? get message => _message;
  String? _purchaseSheetProduct;
  bool _preparingPurchase = false;
  final _pendingProducts = <String>{};
  final _completedThisRun = <String>{};
  final _consumedThisRun = <String>{};
  final _unfinished = <String, StorePurchaseUpdate>{};
  StreamSubscription<StorePurchaseUpdate>? _subscription;
  Future<void> _eventQueue = Future<void>.value();
  final _settingsReady = Completer<void>();
  Future<void> get purchaseSettingsReady => _settingsReady.future;
  Future<void>? _initializing;

  Future<void> initialize() => _initializing ??= _initialize();

  Future<void> _initialize() async {
    _subscription = gateway.purchaseUpdates.listen(
      _enqueue,
      onError: (Object error, StackTrace stack) => _streamError(error, stack),
    );
    try {
      final loaded = await settings.loadPurchaseSettings();
      _settingsLoaded = true;
      if (!_disposed) _adsRemoved.value = loaded.adRemovalPurchased;
      _localSettings = loaded;
    } catch (error, stack) {
      debugPrint('purchase settings load failed: $error\n$stack');
      _setMessage(PurchaseMessages.settingsLoadFailed);
    }
    _settingsReady.complete();
    await refreshProducts();
    if (!_settingsLoaded) return;
    if (gateway.restoreListsAllOwned) {
      await _restore(userRequested: false);
    } else {
      await refreshEntitlement();
    }
  }

  Future<AdRemovalEntitlement>? _entitlementCheck;

  /// Retries outstanding purchases on resume and reconciles ownership using
  /// the silent Play purchase query or the local StoreKit entitlement.
  Future<AdRemovalEntitlement> refreshEntitlement() {
    if (_disposed) {
      return Future.value(AdRemovalEntitlement.unknown);
    }
    if (gateway.restoreListsAllOwned) {
      return _restore(
        userRequested: false,
        silent: true,
      ).then((_) => AdRemovalEntitlement.unknown);
    }
    return _entitlementCheck ??= _serialize(() async {
      await _retryPaid();
      return _checkEntitlement();
    }).whenComplete(() => _entitlementCheck = null);
  }

  Future<AdRemovalEntitlement> _checkEntitlement({
    bool grantOwned = true,
  }) async {
    await _settingsReady.future;
    if (!_settingsLoaded) return AdRemovalEntitlement.unknown;
    final AdRemovalEntitlement result;
    try {
      result = await gateway.checkAdRemovalEntitlement();
    } catch (error, stack) {
      debugPrint('entitlement check failed: $error\n$stack');
      return AdRemovalEntitlement.unknown;
    }
    if (_disposed) return result;
    final owned = _localSettings.adRemovalPurchased;
    if (result == AdRemovalEntitlement.owned &&
        !owned &&
        grantOwned &&
        !_unfinished.values.any(
          (update) => update.productId == PurchaseProductIds.removeAds,
        )) {
      final saved = await _saveSettings(
        _localSettings.copyWith(adRemovalPurchased: true),
      );
      if (!saved) {
        _setMessage(PurchaseMessages.adRemovalSaveFailed);
        return AdRemovalEntitlement.unknown;
      }
      _notify();
    } else if (result == AdRemovalEntitlement.revoked && owned) {
      final saved = await _saveSettings(
        _localSettings.copyWith(adRemovalPurchased: false),
      );
      if (!saved) {
        _setMessage(PurchaseMessages.settingsSaveFailed);
        return AdRemovalEntitlement.unknown;
      }
      _setMessage(PurchaseMessages.adRemovalRevoked);
    }
    return result;
  }

  PurchaseSettings _localSettings = PurchaseSettings();

  Future<void> refreshProducts() async {
    _loadingProducts = true;
    _notify();
    try {
      final result = await gateway.queryProducts(PurchaseProductIds.all);
      _products
        ..clear()
        ..addAll(result.products);
      _productsAvailable = result.available;
      _productQueryFailed = result.errorMessage != null;
    } catch (error, stack) {
      debugPrint('purchase product query failed: $error\n$stack');
      _products.clear();
      _productsAvailable = false;
      _productQueryFailed = true;
    } finally {
      _loadingProducts = false;
      _notify();
    }
  }

  bool canPurchase(String productId) =>
      !_disposed &&
      _settingsLoaded &&
      !_loadingProducts &&
      !_restoreInProgress &&
      _productsAvailable &&
      !_productQueryFailed &&
      _products.containsKey(productId) &&
      !_preparingPurchase &&
      _purchaseSheetProduct == null &&
      !_pendingProducts.contains(productId) &&
      !(productId == PurchaseProductIds.removeAds && isAdRemovalPurchased);

  PurchaseMessages unavailableReason(String productId) {
    if (!_settingsLoaded) return PurchaseMessages.restoreRequired;
    if (_loadingProducts) return PurchaseMessages.loadingPrices;
    if (!_productsAvailable) return PurchaseMessages.unavailable;
    if (_productQueryFailed) return PurchaseMessages.queryFailed;
    if (!_products.containsKey(productId)) {
      return PurchaseMessages.missingProduct;
    }
    return PurchaseMessages.purchaseUnavailable;
  }

  Future<void> purchase(String productId) async {
    if (!canPurchase(productId)) return;
    try {
      _preparingPurchase = true;
      _notify();
      if (_reconcileBeforePurchase) {
        _reconcileBeforePurchase = false;
        await refreshEntitlement();
      }
      final finished = await _serialize(() => _retryPaid(productId));
      _preparingPurchase = false;
      if (!finished || !canPurchase(productId)) {
        _notify();
        return;
      }
      _purchaseSheetProduct = productId;
      _setMessage(PurchaseMessages.connectingToStore);
      final launched = await gateway.buy(
        productId: productId,
        consumable: PurchaseProductIds.support.contains(productId),
      );
      if (!launched) {
        if (_purchaseSheetProduct == productId) _purchaseSheetProduct = null;
        _setMessage(PurchaseMessages.purchaseLaunchFailed);
      }
    } catch (error, stack) {
      debugPrint('purchase launch failed: $error\n$stack');
      _preparingPurchase = false;
      if (_purchaseSheetProduct == productId) _purchaseSheetProduct = null;
      _setMessage(PurchaseMessages.purchaseFailed);
    }
    _notify();
  }

  Future<void> restorePurchases() => _restore(userRequested: true);

  Future<void> _restore({
    required bool userRequested,
    bool silent = false,
  }) async {
    await _settingsReady.future;
    if (_disposed || !_settingsLoaded || _restoreInProgress) return;
    _restoreInProgress = true;
    _silentOwnedQuery = silent;
    _restoreSawAds = false;
    _restoreFailed = false;
    if (userRequested) _setMessage(PurchaseMessages.checkingPurchases);
    try {
      if (gateway.restoreListsAllOwned) {
        await _serialize(() => _retryPaid());
      }
      final result = await gateway.restorePurchases();
      await Future<void>.delayed(Duration.zero);
      await _eventQueue;
      if (result.canceled) {
        if (userRequested) _setMessage(PurchaseMessages.restoreCanceled);
        return;
      }
      if (!gateway.restoreListsAllOwned) {
        await _serialize(() => _retryPaid());
      }
      if (!result.succeeded || _restoreFailed) {
        if (userRequested) _setMessage(PurchaseMessages.restoreFailed);
        return;
      }
      if (!gateway.restoreListsAllOwned) {
        // A foreground check started before sync can still be in flight.
        await _entitlementCheck;
        final entitlement = await _serialize(() => _checkEntitlement());
        if (userRequested) {
          _setMessage(switch (entitlement) {
            AdRemovalEntitlement.owned || AdRemovalEntitlement.notFound
                when _localSettings.adRemovalPurchased =>
              PurchaseMessages.adRemovalActive,
            AdRemovalEntitlement.revoked || AdRemovalEntitlement.notFound =>
              PurchaseMessages.noAdRemovalToRestore,
            _ => PurchaseMessages.restoreFailed,
          });
        }
        return;
      }
      final message = await _serialize(() async {
        if (_restoreFailed) return PurchaseMessages.restoreFailed;
        if (_restoreSawAds) return PurchaseMessages.adRemovalRestored;
        final saved = await _saveSettings(
          _localSettings.copyWith(adRemovalPurchased: false),
        );
        return saved
            ? PurchaseMessages.tipsCannotBeRestored
            : PurchaseMessages.settingsSaveFailed;
      });
      if (userRequested) _setMessage(message);
    } catch (error, stack) {
      debugPrint('purchase restore failed: $error\n$stack');
      if (userRequested) _setMessage(PurchaseMessages.restoreFailed);
    } finally {
      _silentOwnedQuery = false;
      _restoreInProgress = false;
      _notify();
    }
  }

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _eventQueue.then((_) => operation());
    _eventQueue = result.then<void>((_) {}, onError: _streamError);
    return result;
  }

  void _enqueue(StorePurchaseUpdate update) {
    _serialize(() => _handleUpdate(update));
  }

  Future<void> _handleUpdate(
    StorePurchaseUpdate update, {
    bool retry = false,
  }) async {
    await _settingsReady.future;
    if (!retry &&
        (update.status == StorePurchaseStatus.restored ||
            update.status == StorePurchaseStatus.purchased) &&
        update.productId == PurchaseProductIds.removeAds &&
        _restoreInProgress) {
      _restoreSawAds = true;
    }
    if (update.status == StorePurchaseStatus.error && _restoreInProgress) {
      _restoreFailed = true;
    }

    final alreadyProcessed =
        update.persistentTransactionId != null &&
        _localSettings.processedTransactionIds.contains(
          update.persistentTransactionId,
        );
    final entitlementNeedsApplying =
        update.productId == PurchaseProductIds.removeAds &&
        !_localSettings.adRemovalPurchased;
    try {
      if (!_settingsLoaded) {
        _restoreFailed = true;
        _setMessage(PurchaseMessages.settingsLoadFailed);
        return;
      }
      final paid =
          update.status == StorePurchaseStatus.purchased ||
          update.status == StorePurchaseStatus.restored;
      final tip = PurchaseProductIds.support.contains(update.productId);
      if (!gateway.restoreListsAllOwned &&
          tip &&
          update.status == StorePurchaseStatus.restored) {
        return;
      }
      var revoked = false;
      if (paid && (tip || update.productId == PurchaseProductIds.removeAds)) {
        // StoreKit replays a finished transaction; requeueing it would block
        // later purchases because the native lookup no longer finds it.
        if (_completedThisRun.contains(update.transactionKey) &&
            !gateway.restoreListsAllOwned) {
          // A later refund of a purchase finished this run still revokes it.
          if (update.productId == PurchaseProductIds.removeAds) {
            await _checkEntitlement(grantOwned: false);
          }
          return;
        }
        _unfinished[update.transactionKey] = update;
        if (!gateway.restoreListsAllOwned && tip) {
          final verification = await gateway.verifyTip(update);
          if (verification == TipVerification.missing) {
            // Not an unfinished verified transaction: either unverified, or
            // finished earlier (e.g. a later refund update). There is nothing to
            // deliver or finish, and keeping it queued would block the next tip.
            _unfinished.remove(update.transactionKey);
            if (update.productId == _purchaseSheetProduct) {
              _setMessage(PurchaseMessages.purchaseFailed);
            }
            return;
          }
          revoked = verification == TipVerification.revoked;
        }
      }
      if (!gateway.restoreListsAllOwned &&
          update.productId == PurchaseProductIds.removeAds &&
          paid) {
        // StoreKit can report an unverified direct purchase as purchased.
        // A foreground check already in flight may predate this transaction.
        final wasOwned = _localSettings.adRemovalPurchased;
        final entitlement = await _checkEntitlement(grantOwned: false);
        if (_disposed) return;
        // Only this transaction's own revocation may finish it without
        // delivery; an older refund of the product must not consume a new
        // payment. The product summary can be inconclusive (unknown) while the
        // exact transaction is a verified refund, so ask about it directly.
        // A failed revocation write leaves the grant saved; keep the
        // transaction queued until the revocation is stored.
        final verification = entitlement == AdRemovalEntitlement.owned
            ? null
            : await gateway.verifyTip(update);
        if (_disposed) return;
        final ownRefund = verification == TipVerification.revoked;
        // This exact purchase is refunded and nothing verified grants ad
        // removal, so clear a grant an inconclusive summary left in place.
        if (ownRefund && _localSettings.adRemovalPurchased) {
          final saved = await _saveSettings(
            _localSettings.copyWith(adRemovalPurchased: false),
          );
          _setMessage(
            saved
                ? PurchaseMessages.adRemovalRevoked
                : PurchaseMessages.settingsSaveFailed,
          );
        }
        revoked = ownRefund && !_localSettings.adRemovalPurchased;
        if (_disposed) return;
        if (entitlement != AdRemovalEntitlement.owned && !revoked) {
          // A refund of a transaction finished earlier (e.g. in a previous
          // session) is no longer unfinished: nothing is left to finish, so
          // drop it instead of blocking later purchases.
          final settled =
              entitlement == AdRemovalEntitlement.revoked &&
              verification == TipVerification.missing;
          if (settled) _unfinished.remove(update.transactionKey);
          if (!settled || !wasOwned) {
            _setMessage(PurchaseMessages.purchaseFailed);
          }
          return;
        }
        if (revoked &&
            !wasOwned &&
            !_completedThisRun.contains(update.transactionKey)) {
          _setMessage(PurchaseMessages.purchaseFailed);
        }
      }
      if (!revoked &&
          (!paid || !alreadyProcessed || entitlementNeedsApplying)) {
        if (!await _deliver(update)) {
          if (paid) _restoreFailed = true;
          return;
        }
      }
      if (gateway.restoreListsAllOwned &&
          paid &&
          PurchaseProductIds.support.contains(update.productId) &&
          !update.autoConsumeFailed) {
        if (!_consumedThisRun.contains(update.transactionKey)) {
          await gateway.consumePurchase(update);
          _consumedThisRun.add(update.transactionKey);
        }
      } else if (update.pendingCompletePurchase) {
        if (!_completedThisRun.contains(update.transactionKey)) {
          await gateway.completePurchase(update);
          _completedThisRun.add(update.transactionKey);
        }
      }
      if (paid) _unfinished.remove(update.transactionKey);
    } catch (error, stack) {
      _restoreFailed = true;
      debugPrint('purchase delivery failed: $error\n$stack');
      _setMessage(PurchaseMessages.purchaseFailed);
    } finally {
      if (!retry &&
          (update.productId == _purchaseSheetProduct ||
              update.productId.isEmpty)) {
        _purchaseSheetProduct = null;
      }
      if (!retry && update.status != StorePurchaseStatus.pending) {
        _pendingProducts.remove(update.productId);
      }
      _notify();
    }
  }

  Future<bool> _retryPaid([String? productId]) async {
    var finished = true;
    for (final update in _unfinished.values.toList()) {
      if (productId != null && update.productId != productId) continue;
      await _handleUpdate(update, retry: true);
      if (_unfinished.containsKey(update.transactionKey)) finished = false;
    }
    return finished;
  }

  Future<bool> _deliver(StorePurchaseUpdate update) async {
    switch (update.status) {
      case StorePurchaseStatus.pending:
        _pendingProducts.add(update.productId);
        _setMessage(PurchaseMessages.pending);
        return false;
      case StorePurchaseStatus.canceled:
        _setMessage(PurchaseMessages.canceled);
        return true;
      case StorePurchaseStatus.error:
        _setMessage(PurchaseMessages.purchaseFailed);
        return true;
      case StorePurchaseStatus.purchased:
      case StorePurchaseStatus.restored:
        return _deliverCompleted(update);
    }
  }

  Future<bool> _deliverCompleted(StorePurchaseUpdate update) async {
    // On Google Play a restored support payment is one that was paid but never
    // consumed (it completed after a restart, or consumption failed). It is
    // thanked once here and consumed in _handleUpdate so it can be bought again.
    if (update.productId != PurchaseProductIds.removeAds &&
        !PurchaseProductIds.support.contains(update.productId)) {
      _setMessage(PurchaseMessages.purchaseFailed);
      return false;
    }

    final isAdRemoval = update.productId == PurchaseProductIds.removeAds;
    final id = update.persistentTransactionId;
    if (!isAdRemoval && id == null) {
      _setMessage(PurchaseMessages.purchaseSaveFailed);
      return false;
    }
    final nextIds = {..._localSettings.processedTransactionIds, ?id};
    final next = _localSettings.copyWith(
      adRemovalPurchased: isAdRemoval
          ? true
          : _localSettings.adRemovalPurchased,
      processedTransactionIds: nextIds,
    );
    final saved = await _saveSettings(next);
    if (!saved) {
      _setMessage(
        isAdRemoval
            ? PurchaseMessages.adRemovalSaveFailed
            : PurchaseMessages.purchaseSaveFailed,
      );
      return false;
    }
    if (isAdRemoval) {
      _setMessage(
        update.status == StorePurchaseStatus.restored
            ? PurchaseMessages.adRemovalRestored
            : PurchaseMessages.adRemovalEnabled,
      );
    } else {
      _setMessage(PurchaseMessages.thankYou);
    }
    return true;
  }

  Future<bool> _saveSettings(PurchaseSettings next) async {
    try {
      await settings.savePurchaseSettings(next);
      _localSettings = next;
      if (!_disposed) _adsRemoved.value = next.adRemovalPurchased;
      _settingsLoaded = true;
      return true;
    } catch (error, stack) {
      debugPrint('purchase settings save failed: $error\n$stack');
      return false;
    }
  }

  void _streamError(Object error, StackTrace stack) {
    _purchaseSheetProduct = null;
    _reconcileBeforePurchase = true;
    debugPrint('purchase stream failed: $error\n$stack');
    if (_restoreInProgress) _restoreFailed = true;
    _setMessage(PurchaseMessages.purchaseFailed);
  }

  void _setMessage(PurchaseMessages message) {
    if (_silentOwnedQuery) return;
    _message = message;
    _notify();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(_subscription?.cancel());
    _adsRemoved.dispose();
    super.dispose();
  }
}
