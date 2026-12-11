import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/purchase/purchase_controller.dart';
import 'package:pdf_no_app/purchase/purchase_gateway.dart';

class _FakeGateway implements PurchaseGateway {
  @override
  bool restoreListsAllOwned = true;
  final updates = StreamController<StorePurchaseUpdate>.broadcast(sync: true);
  StoreRestoreResult restoreResult = const StoreRestoreResult.failure();
  bool available = true;
  Future<void> Function()? onRestore;
  final purchases = <String>[];
  final completions = <String>[];
  var buyCalls = 0;

  @override
  Stream<StorePurchaseUpdate> get purchaseUpdates => updates.stream;

  @override
  Future<StoreProductQuery> queryProducts(Set<String> productIds) async =>
      StoreProductQuery(
        available: available,
        products: available
            ? {
                for (final id in productIds)
                  id: StoreProduct(id: id, title: id, price: '¥100'),
              }
            : const {},
      );

  @override
  Future<bool> buy({
    required String productId,
    required bool consumable,
  }) async {
    buyCalls++;
    purchases.add('$productId:$consumable');
    return true;
  }

  @override
  Future<StoreRestoreResult> restorePurchases() async {
    await onRestore?.call();
    return restoreResult;
  }

  @override
  Future<void> completePurchase(StorePurchaseUpdate purchase) async {
    completions.add(purchase.transactionKey);
  }

  void emit(
    String productId,
    StorePurchaseStatus status,
    String transactionId, {
    bool complete = true,
  }) {
    updates.add(
      StorePurchaseUpdate(
        productId: productId,
        status: status,
        transactionKey: 'key:$transactionId',
        persistentTransactionId: 'purchase:$transactionId',
        pendingCompletePurchase: complete,
      ),
    );
  }

  Future<void> close() => updates.close();
}

Future<PurchaseController> _controller(
  _FakeGateway gateway, {
  InMemorySettingsStore? settings,
}) async {
  final controller = PurchaseController(
    gateway: gateway,
    settings: settings ?? InMemorySettingsStore(),
  );
  await controller.initialize();
  return controller;
}

Future<void> _drain() => Future<void>.delayed(const Duration(milliseconds: 1));

void main() {
  test(
    'pending grants nothing, later success grants once and completes once',
    () async {
      final gateway = _FakeGateway();
      final settings = InMemorySettingsStore();
      final controller = await _controller(gateway, settings: settings);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });

      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.pending,
        'ad-1',
        complete: false,
      );
      await _drain();
      expect(controller.isAdRemovalPurchased, isFalse);
      expect(controller.message, contains('保留中'));

      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.purchased,
        'ad-1',
      );
      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.purchased,
        'ad-1',
      );
      await _drain();
      expect(controller.isAdRemovalPurchased, isTrue);
      expect(
        (await settings.loadPurchaseSettings()).adRemovalPurchased,
        isTrue,
      );
      expect(controller.message, '広告削除が有効になりました。');
      expect(gateway.completions, ['key:ad-1']);
    },
  );

  test(
    'cancellation and errors never grant the ad-removal entitlement',
    () async {
      final gateway = _FakeGateway();
      final controller = await _controller(gateway);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });

      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.canceled,
        'cancel-1',
      );
      await _drain();
      expect(controller.message, '購入をキャンセルしました。');
      expect(controller.isAdRemovalPurchased, isFalse);

      await controller.purchase(PurchaseProductIds.removeAds);
      gateway.emit('', StorePurchaseStatus.canceled, 'cancel-empty');
      await _drain();
      expect(controller.canPurchase(PurchaseProductIds.removeAds), isTrue);

      gateway.emit(
        PurchaseProductIds.supportMedium,
        StorePurchaseStatus.pending,
        'cancel-pending',
        complete: false,
      );
      await _drain();
      gateway.emit(
        PurchaseProductIds.supportMedium,
        StorePurchaseStatus.canceled,
        'cancel-pending',
      );
      await _drain();
      expect(controller.isAdRemovalPurchased, isFalse);
      expect(controller.message, '購入をキャンセルしました。');

      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.error,
        'error-1',
      );
      await _drain();
      expect(controller.message, PurchaseMessages.purchaseFailed);
      expect(controller.isAdRemovalPurchased, isFalse);
      expect(gateway.completions, [
        'key:cancel-1',
        'key:cancel-empty',
        'key:cancel-pending',
        'key:error-1',
      ]);
    },
  );

  test(
    'tips thank once per transaction, complete once, and allow repurchase',
    () async {
      final gateway = _FakeGateway();
      final settings = InMemorySettingsStore();
      final controller = await _controller(gateway, settings: settings);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });

      await controller.purchase(PurchaseProductIds.supportSmall);
      expect(gateway.purchases, ['support_small:true']);
      gateway.emit(
        PurchaseProductIds.supportSmall,
        StorePurchaseStatus.purchased,
        'tip-1',
      );
      gateway.emit(
        PurchaseProductIds.supportSmall,
        StorePurchaseStatus.purchased,
        'tip-1',
      );
      await _drain();
      expect(controller.message, '応援ありがとうございます。');
      expect(gateway.completions, ['key:tip-1']);
      expect(controller.isAdRemovalPurchased, isFalse);

      await controller.purchase(PurchaseProductIds.supportSmall);
      gateway.emit(
        PurchaseProductIds.supportSmall,
        StorePurchaseStatus.purchased,
        'tip-2',
      );
      await _drain();
      expect(gateway.purchases, ['support_small:true', 'support_small:true']);
      expect(gateway.completions, ['key:tip-1', 'key:tip-2']);
      expect((await settings.loadPurchaseSettings()).processedTransactionIds, {
        'purchase:tip-1',
        'purchase:tip-2',
      });
    },
  );

  test(
    'restore only removes a local entitlement after a successful empty result',
    () async {
      final gateway = _FakeGateway();
      final settings = InMemorySettingsStore()
        ..purchaseSettings = PurchaseSettings(adRemovalPurchased: true);
      final controller = await _controller(gateway, settings: settings);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });
      expect(controller.isAdRemovalPurchased, isTrue);

      gateway.restoreResult = const StoreRestoreResult.failure();
      await controller.restorePurchases();
      expect(controller.isAdRemovalPurchased, isTrue);
      expect(controller.message, PurchaseMessages.restoreFailed);

      gateway.restoreResult = const StoreRestoreResult.success();
      await controller.restorePurchases();
      expect(controller.isAdRemovalPurchased, isFalse);
      expect(controller.message, contains('応援（チップ）は復元できません'));
    },
  );

  test(
    'StoreKit-style restore never runs at launch and never revokes',
    () async {
      var restoreCalls = 0;
      final gateway = _FakeGateway()
        ..restoreListsAllOwned = false
        ..restoreResult = const StoreRestoreResult.success()
        ..onRestore = () async => restoreCalls++;
      final settings = InMemorySettingsStore()
        ..purchaseSettings = PurchaseSettings(adRemovalPurchased: true);
      final controller = await _controller(gateway, settings: settings);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });
      expect(restoreCalls, 0);

      await controller.restorePurchases();
      expect(restoreCalls, 1);
      expect(controller.isAdRemovalPurchased, isTrue);
      expect(controller.message, contains('広告削除は有効です'));
    },
  );

  test(
    'restored ad removal is kept while restored tips are not re-awarded',
    () async {
      final gateway = _FakeGateway();
      final settings = InMemorySettingsStore()
        ..purchaseSettings = PurchaseSettings(
          processedTransactionIds: {'purchase:restore-ad'},
        );
      final controller = await _controller(gateway, settings: settings);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });
      gateway.restoreResult = const StoreRestoreResult.success();
      gateway.onRestore = () async {
        gateway.emit(
          PurchaseProductIds.removeAds,
          StorePurchaseStatus.restored,
          'restore-ad',
        );
        gateway.emit(
          PurchaseProductIds.supportSmall,
          StorePurchaseStatus.restored,
          'restore-tip',
        );
      };

      await controller.restorePurchases();
      expect(controller.isAdRemovalPurchased, isTrue);
      expect(controller.message, '広告削除を復元しました。');
      expect(gateway.completions, ['key:restore-ad', 'key:restore-tip']);
      expect(
        (await controller.settings.loadPurchaseSettings())
            .processedTransactionIds,
        {'purchase:restore-ad'},
      );
    },
  );

  test('offline product lookup disables purchases with a reason', () async {
    final gateway = _FakeGateway()..available = false;
    final controller = await _controller(gateway);
    addTearDown(() async {
      controller.dispose();
      await gateway.close();
    });

    expect(controller.product(PurchaseProductIds.removeAds), isNull);
    expect(controller.canPurchase(PurchaseProductIds.removeAds), isFalse);
    expect(
      controller.unavailableReason(PurchaseProductIds.removeAds),
      PurchaseMessages.unavailable,
    );
    await controller.purchase(PurchaseProductIds.removeAds);
    expect(gateway.buyCalls, 0);
  });

  test(
    'purchase replay after restart does not show a second tip thanks',
    () async {
      final gateway = _FakeGateway();
      final settings = InMemorySettingsStore()
        ..purchaseSettings = PurchaseSettings(
          processedTransactionIds: {'purchase:old-tip'},
        );
      final controller = await _controller(gateway, settings: settings);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });

      gateway.emit(
        PurchaseProductIds.supportSmall,
        StorePurchaseStatus.purchased,
        'old-tip',
      );
      await _drain();
      expect(controller.message, isNull);
      expect(gateway.completions, ['key:old-tip']);
    },
  );

  test(
    'double tap is guarded and product price comes from the store',
    () async {
      final gateway = _FakeGateway();
      final controller = await _controller(gateway);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });

      expect(controller.product(PurchaseProductIds.removeAds)?.price, '¥100');
      await Future.wait([
        controller.purchase(PurchaseProductIds.removeAds),
        controller.purchase(PurchaseProductIds.supportSmall),
        controller.purchase(PurchaseProductIds.supportMedium),
      ]);
      expect(gateway.buyCalls, 1);
    },
  );
}
