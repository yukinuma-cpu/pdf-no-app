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
  bool _restoreSawAds = false;
  bool _restoreFailed = false;
  bool _userRequestedRestore = false;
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

  /// Re-reads the store's ad-removal entitlement (iOS) and applies a refund or
  /// revocation. Never asks for a sign-in. Concurrent calls share one check.
  /// Call when the app returns to the foreground.
  Future<AdRemovalEntitlement> refreshEntitlement() {
    if (_disposed || gateway.restoreListsAllOwned) {
      return Future.value(AdRemovalEntitlement.unknown);
    }
    return _entitlementCheck ??= _serialize(() async {
      await _retryFinishing();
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
    if (result == AdRemovalEntitlement.owned && !owned && grantOwned) {
      final saved = await _saveSettings(
        _localSettings.copyWith(adRemovalPurchased: true),
      );
      if (!saved) _setMessage(PurchaseMessages.adRemovalSaveFailed);
      _notify();
    } else if (result == AdRemovalEntitlement.revoked && owned) {
      final saved = await _saveSettings(
        _localSettings.copyWith(adRemovalPurchased: false),
      );
      if (saved) _setMessage(PurchaseMessages.adRemovalRevoked);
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
      if (!gateway.restoreListsAllOwned) {
        _preparingPurchase = true;
        _notify();
        final finished = await _serialize(() => _retryFinishing(productId));
        _preparingPurchase = false;
        if (!finished || !canPurchase(productId)) {
          _notify();
          return;
        }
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

  Future<void> _restore({required bool userRequested}) async {
    await _settingsReady.future;
    if (_restoreInProgress) return;
    _restoreInProgress = true;
    _restoreSawAds = false;
    _restoreFailed = false;
    _userRequestedRestore = userRequested;
    if (userRequested) _setMessage(PurchaseMessages.checkingPurchases);
    try {
      final result = await gateway.restorePurchases();
      await Future<void>.delayed(Duration.zero);
      await _eventQueue;
      if (result.canceled) {
        if (userRequested) _setMessage(PurchaseMessages.restoreCanceled);
        return;
      }
      if (!result.succeeded || _restoreFailed) {
        if (userRequested) _setMessage(PurchaseMessages.restoreFailed);
        return;
      }
      if (!gateway.restoreListsAllOwned) {
        // A foreground check started before sync can still be in flight.
        await _entitlementCheck;
        final entitlement = await refreshEntitlement();
        if (userRequested) {
          _setMessage(switch (entitlement) {
            AdRemovalEntitlement.owned when _localSettings.adRemovalPurchased =>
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
      _restoreInProgress = false;
      _userRequestedRestore = false;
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

  Future<void> _handleUpdate(StorePurchaseUpdate update) async {
    await _settingsReady.future;
    if ((update.status == StorePurchaseStatus.restored ||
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
      if (!gateway.restoreListsAllOwned &&
          update.productId == PurchaseProductIds.removeAds &&
          (update.status == StorePurchaseStatus.purchased ||
              update.status == StorePurchaseStatus.restored)) {
        // StoreKit can report an unverified direct purchase as purchased.
        // A foreground check already in flight may predate this transaction.
        final wasOwned = _localSettings.adRemovalPurchased;
        final entitlement = await _checkEntitlement(grantOwned: false);
        if (entitlement != AdRemovalEntitlement.owned) {
          if (!wasOwned || entitlement != AdRemovalEntitlement.revoked) {
            _setMessage(PurchaseMessages.purchaseFailed);
          }
          return;
        }
      }
      final paid =
          update.status == StorePurchaseStatus.purchased ||
          update.status == StorePurchaseStatus.restored;
      if (!paid || !alreadyProcessed || entitlementNeedsApplying) {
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
        if (!await _finish(
          update,
          retryable: paid && !gateway.restoreListsAllOwned,
        )) {
          _restoreFailed = true;
        }
      }
    } catch (error, stack) {
      _restoreFailed = true;
      debugPrint('purchase delivery failed: $error\n$stack');
      _setMessage(PurchaseMessages.purchaseFailed);
    } finally {
      if (update.productId == _purchaseSheetProduct ||
          update.productId.isEmpty) {
        _purchaseSheetProduct = null;
      }
      if (update.status != StorePurchaseStatus.pending) {
        _pendingProducts.remove(update.productId);
      }
      _notify();
    }
  }

  Future<bool> _finish(
    StorePurchaseUpdate update, {
    required bool retryable,
  }) async {
    final key = update.transactionKey;
    if (_completedThisRun.contains(key)) return true;
    try {
      await gateway.completePurchase(update);
      _completedThisRun.add(key);
      _unfinished.remove(key);
      return true;
    } catch (error, stack) {
      if (retryable) _unfinished[key] = update;
      debugPrint('purchase completion failed: $error\n$stack');
      _setMessage(PurchaseMessages.purchaseFailed);
      return false;
    }
  }

  Future<bool> _retryFinishing([String? productId]) async {
    var finished = true;
    for (final update in _unfinished.values.toList()) {
      if (productId != null && update.productId != productId) continue;
      if (!await _finish(update, retryable: true)) finished = false;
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
    if (update.status == StorePurchaseStatus.restored &&
        update.productId != PurchaseProductIds.removeAds &&
        !gateway.restoreListsAllOwned) {
      if (_userRequestedRestore) {
        _setMessage(PurchaseMessages.tipRestoreUnsupported);
      }
      return false;
    }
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
    debugPrint('purchase stream failed: $error\n$stack');
    if (_restoreInProgress) _restoreFailed = true;
    _setMessage(PurchaseMessages.purchaseFailed);
  }

  void _setMessage(PurchaseMessages message) {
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
