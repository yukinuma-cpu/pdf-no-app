import 'dart:async';

import 'package:flutter/foundation.dart';

import '../home/settings_store.dart';
import 'purchase_gateway.dart';

abstract final class PurchaseMessages {
  static const unavailable = 'ストアに接続できません。ネット接続を確認してください。';
  static const missingProduct = '商品情報を取得できません。ストアの設定を確認してください。';
  static const queryFailed = '価格を取得できませんでした。時間をおいて再度お試しください。';
  static const purchaseFailed = '購入を完了できませんでした。時間をおいて再度お試しください。';
  static const restoreFailed = '購入を確認できませんでした。ネット接続を確認して再試行してください。';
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
  String? _message;
  String? get message => _message;
  final _purchasing = <String>{};
  final _completedThisRun = <String>{};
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
      _setMessage('購入状態を読み込めません。広告を表示せず、復元をお試しください。');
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
    return _entitlementCheck ??= _checkEntitlement().whenComplete(
      () => _entitlementCheck = null,
    );
  }

  Future<AdRemovalEntitlement> _checkEntitlement() async {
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
    if (result == AdRemovalEntitlement.owned && !owned) {
      await _saveSettings(_localSettings.copyWith(adRemovalPurchased: true));
      _notify();
    } else if (result == AdRemovalEntitlement.revoked && owned) {
      final saved = await _saveSettings(
        _localSettings.copyWith(adRemovalPurchased: false),
      );
      if (saved) _setMessage('広告削除の購入が取り消されたため、広告を表示します。');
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
      _purchasing.isEmpty &&
      !(productId == PurchaseProductIds.removeAds && isAdRemovalPurchased);

  String unavailableReason(String productId) {
    if (!_settingsLoaded) return '購入状態を確認できません。購入を復元してください。';
    if (_loadingProducts) return '価格を読み込み中です。';
    if (!_productsAvailable) return PurchaseMessages.unavailable;
    if (_productQueryFailed) return PurchaseMessages.queryFailed;
    if (!_products.containsKey(productId)) {
      return PurchaseMessages.missingProduct;
    }
    return '購入できません。';
  }

  Future<void> purchase(String productId) async {
    if (!canPurchase(productId) || !_purchasing.add(productId)) return;
    _setMessage('ストアに接続しています。');
    try {
      final launched = await gateway.buy(
        productId: productId,
        consumable: PurchaseProductIds.support.contains(productId),
      );
      if (!launched) {
        _purchasing.remove(productId);
        _setMessage('購入を開始できませんでした。時間をおいて再度お試しください。');
      }
    } catch (error, stack) {
      debugPrint('purchase launch failed: $error\n$stack');
      _purchasing.remove(productId);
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
    if (userRequested) _setMessage('購入を確認しています。');
    try {
      final result = await gateway.restorePurchases();
      await Future<void>.delayed(Duration.zero);
      await _eventQueue;
      if (result.canceled) {
        if (userRequested) _setMessage('購入の復元をキャンセルしました。');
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
              '広告削除は有効です。応援（チップ）は復元できません。',
            AdRemovalEntitlement.revoked || AdRemovalEntitlement.notFound =>
              '復元できる広告削除の購入はありません。応援（チップ）は復元できません。',
            _ => PurchaseMessages.restoreFailed,
          });
        }
        return;
      }
      if (_restoreSawAds) {
        if (userRequested) _setMessage('広告削除を復元しました。');
        return;
      }
      final next = _localSettings.copyWith(adRemovalPurchased: false);
      final saved = await _saveSettings(next);
      if (userRequested) {
        _setMessage(
          saved
              ? '復元できる広告削除の購入はありません。応援（チップ）は復元できません。'
              : '購入状態を保存できませんでした。もう一度お試しください。',
        );
      }
    } catch (error, stack) {
      debugPrint('purchase restore failed: $error\n$stack');
      if (userRequested) _setMessage(PurchaseMessages.restoreFailed);
    } finally {
      _restoreInProgress = false;
      _userRequestedRestore = false;
      _notify();
    }
  }

  void _enqueue(StorePurchaseUpdate update) {
    _eventQueue = _eventQueue.then((_) => _handleUpdate(update)).catchError((
      Object error,
      StackTrace stack,
    ) {
      _streamError(error, stack);
    });
  }

  Future<void> _handleUpdate(StorePurchaseUpdate update) async {
    await _settingsReady.future;
    if (update.status == StorePurchaseStatus.restored &&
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
    final restoredEntitlementNeedsApplying =
        update.status == StorePurchaseStatus.restored &&
        update.productId == PurchaseProductIds.removeAds &&
        !_localSettings.adRemovalPurchased;
    try {
      if (!alreadyProcessed || restoredEntitlementNeedsApplying) {
        await _deliver(update);
      }
    } catch (error, stack) {
      debugPrint('purchase delivery failed: $error\n$stack');
      _setMessage(PurchaseMessages.purchaseFailed);
    } finally {
      if (update.status != StorePurchaseStatus.pending) {
        if (update.productId.isEmpty ||
            update.status == StorePurchaseStatus.canceled ||
            update.status == StorePurchaseStatus.error) {
          _purchasing.clear();
        } else {
          _purchasing.remove(update.productId);
        }
      }
      if (update.productId == PurchaseProductIds.removeAds &&
          !gateway.restoreListsAllOwned &&
          !_restoreInProgress &&
          (update.status == StorePurchaseStatus.purchased ||
              update.status == StorePurchaseStatus.restored)) {
        unawaited(refreshEntitlement());
      }
      final consumeLeftoverSupport =
          gateway.restoreListsAllOwned &&
          update.status == StorePurchaseStatus.restored &&
          PurchaseProductIds.support.contains(update.productId);
      if (consumeLeftoverSupport &&
          !_completedThisRun.contains(update.transactionKey)) {
        try {
          await gateway.consumePurchase(update);
          _completedThisRun.add(update.transactionKey);
        } catch (error, stack) {
          // Retried at the next launch's purchase query.
          debugPrint('support consumption failed: $error\n$stack');
        }
      } else if (update.pendingCompletePurchase &&
          !_completedThisRun.contains(update.transactionKey)) {
        try {
          await gateway.completePurchase(update);
          _completedThisRun.add(update.transactionKey);
        } catch (error, stack) {
          debugPrint('purchase completion failed: $error\n$stack');
          _setMessage(PurchaseMessages.purchaseFailed);
        }
      }
      _notify();
    }
  }

  Future<void> _deliver(StorePurchaseUpdate update) async {
    switch (update.status) {
      case StorePurchaseStatus.pending:
        _purchasing.add(update.productId);
        _setMessage('購入は保留中です。承認されるまで権利は有効になりません。');
        return;
      case StorePurchaseStatus.canceled:
        _setMessage('購入をキャンセルしました。');
        return;
      case StorePurchaseStatus.error:
        _setMessage(PurchaseMessages.purchaseFailed);
        return;
      case StorePurchaseStatus.purchased:
      case StorePurchaseStatus.restored:
        await _deliverCompleted(update);
    }
  }

  Future<void> _deliverCompleted(StorePurchaseUpdate update) async {
    if (update.status == StorePurchaseStatus.restored &&
        update.productId != PurchaseProductIds.removeAds &&
        !gateway.restoreListsAllOwned) {
      if (_userRequestedRestore) {
        _setMessage('応援（チップ）は復元できません。');
      }
      return;
    }
    // On Google Play a restored support payment is one that was paid but never
    // consumed (it completed after a restart, or consumption failed). It is
    // thanked once here and consumed in _handleUpdate so it can be bought again.
    if (update.productId != PurchaseProductIds.removeAds &&
        !PurchaseProductIds.support.contains(update.productId)) {
      _setMessage(PurchaseMessages.purchaseFailed);
      return;
    }

    final nextIds = {..._localSettings.processedTransactionIds};
    if (update.persistentTransactionId case final id?) nextIds.add(id);
    final isAdRemoval = update.productId == PurchaseProductIds.removeAds;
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
            ? '広告削除は購入済みですが保存できませんでした。購入を復元してください。'
            : '購入は完了しましたが、状態を保存できませんでした。',
      );
      return;
    }
    if (isAdRemoval) {
      _setMessage(
        update.status == StorePurchaseStatus.restored
            ? '広告削除を復元しました。'
            : '広告削除が有効になりました。',
      );
    } else {
      _setMessage('応援ありがとうございます。');
    }
  }

  Future<bool> _saveSettings(PurchaseSettings next) async {
    _localSettings = next;
    if (!_disposed) _adsRemoved.value = next.adRemovalPurchased;
    try {
      await settings.savePurchaseSettings(next);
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

  void _setMessage(String message) {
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
