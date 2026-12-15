import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_purchase/in_app_purchase.dart' show PurchaseStatus;
import 'package:in_app_purchase_android/billing_client_wrappers.dart'
    show PurchaseStateWrapper, PurchaseWrapper;
import 'package:in_app_purchase_android/in_app_purchase_android.dart'
    show GooglePlayPurchaseDetails;
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/purchase/purchase_controller.dart';
import 'package:pdf_no_app/purchase/purchase_gateway.dart';

class _RecordingSettings extends InMemorySettingsStore {
  bool fail = false;
  int deliveries = 0;

  @override
  Future<void> savePurchaseSettings(PurchaseSettings settings) async {
    if (fail) throw StateError('write failed');
    if (settings.processedTransactionIds.length >
        purchaseSettings.processedTransactionIds.length) {
      deliveries++;
    }
    await super.savePurchaseSettings(settings);
  }
}

class _FakeGateway implements PurchaseGateway {
  @override
  bool restoreListsAllOwned = true;
  AdRemovalEntitlement entitlement = AdRemovalEntitlement.unknown;
  int entitlementChecks = 0;
  Future<void> Function()? onEntitlementCheck;

  TipVerification tipVerification = TipVerification.verified;
  // Like Transaction.unfinished: a finished transaction is no longer found.
  final finished = <String>{};
  @override
  Future<TipVerification> verifyTip(StorePurchaseUpdate purchase) async =>
      finished.contains(purchase.transactionKey)
      ? TipVerification.missing
      : tipVerification;

  @override
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() async {
    entitlementChecks++;
    await onEntitlementCheck?.call();
    return entitlement;
  }

  final updates = StreamController<StorePurchaseUpdate>.broadcast(sync: true);
  StoreRestoreResult restoreResult = const StoreRestoreResult.failure();
  bool available = true;
  Future<void> Function()? onRestore;
  final purchases = <String>[];
  final completions = <String>[];
  bool failCompletion = false;
  String? ownedTip;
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
    if (ownedTip == productId) return false;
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
    if (failCompletion) throw StateError('finish failed');
    finished.add(purchase.transactionKey);
    if (!restoreListsAllOwned && ownedTip == purchase.productId) {
      ownedTip = null;
    }
  }

  final consumptions = <String>[];
  bool failConsumption = false;

  @override
  Future<void> consumePurchase(StorePurchaseUpdate purchase) async {
    if (failConsumption) throw StateError('consume failed');
    consumptions.add(purchase.transactionKey);
    if (ownedTip == purchase.productId) ownedTip = null;
  }

  void emit(
    String productId,
    StorePurchaseStatus status,
    String transactionId, {
    bool complete = true,
    bool autoConsumeFailed = false,
  }) {
    updates.add(
      StorePurchaseUpdate(
        productId: productId,
        status: status,
        transactionKey: 'key:$transactionId',
        persistentTransactionId: 'purchase:$transactionId',
        pendingCompletePurchase: complete,
        autoConsumeFailed: autoConsumeFailed,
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
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final adRemoval in [true, false]) {
      test(
        '$platform failed write recovers on resume (ad removal: $adRemoval)',
        () async {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final play = platform == TargetPlatform.android;
          final gateway = _FakeGateway()..restoreListsAllOwned = play;
          final settings = _RecordingSettings();
          final controller = await _controller(gateway, settings: settings);
          addTearDown(controller.dispose);
          addTearDown(gateway.close);
          final sku = adRemoval
              ? PurchaseProductIds.removeAds
              : PurchaseProductIds.supportSmall;
          gateway.entitlement = adRemoval
              ? AdRemovalEntitlement.owned
              : AdRemovalEntitlement.notFound;
          settings.fail = true;
          gateway.emit(sku, StorePurchaseStatus.purchased, 'paid');
          await _drain();
          expect(
            controller.message,
            adRemoval
                ? PurchaseMessages.adRemovalSaveFailed
                : PurchaseMessages.purchaseSaveFailed,
          );
          expect(controller.isAdRemovalPurchased, isFalse);
          expect(settings.purchaseSettings.processedTransactionIds, isEmpty);
          expect(gateway.completions, isEmpty);
          expect(gateway.consumptions, isEmpty);

          settings.fail = false;
          await controller.refreshEntitlement();
          expect(settings.deliveries, 1);
          expect(settings.purchaseSettings.processedTransactionIds, {
            'purchase:paid',
          });
          expect(controller.isAdRemovalPurchased, adRemoval);
          if (!play) {
            expect(
              controller.message,
              adRemoval
                  ? PurchaseMessages.adRemovalEnabled
                  : PurchaseMessages.thankYou,
            );
          }
          expect(
            gateway.completions,
            play && !adRemoval ? isEmpty : ['key:paid'],
          );
          expect(
            gateway.consumptions,
            play && !adRemoval ? ['key:paid'] : isEmpty,
          );
        },
      );
    }
  }

  test('a tip finished earlier does not block buying it again', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final gateway = _FakeGateway()
      ..restoreListsAllOwned = false
      ..tipVerification = TipVerification.missing;
    final settings = _RecordingSettings();
    final controller = await _controller(gateway, settings: settings);
    addTearDown(controller.dispose);
    addTearDown(gateway.close);
    final sku = PurchaseProductIds.supportSmall;
    gateway.emit(sku, StorePurchaseStatus.purchased, 'earlier');
    await _drain();
    expect(settings.deliveries, 0);
    expect(gateway.completions, isEmpty);
    expect(controller.message, isNot(PurchaseMessages.purchaseFailed));
    await controller.purchase(sku);
    expect(gateway.buyCalls, 1);
  });
  test(
    'a verified tip update delivers and finishes the same ID once',
    () async {
      final gateway = _FakeGateway()
        ..restoreListsAllOwned = false
        ..tipVerification = TipVerification.missing;
      final settings = _RecordingSettings();
      final controller = await _controller(gateway, settings: settings);
      addTearDown(controller.dispose);
      addTearDown(gateway.close);
      final sku = PurchaseProductIds.supportSmall;
      gateway.emit(sku, StorePurchaseStatus.purchased, 'tip');
      await _drain();
      expect(settings.deliveries, 0);
      expect(gateway.completions, isEmpty);
      gateway.tipVerification = TipVerification.verified;
      gateway.emit(sku, StorePurchaseStatus.purchased, 'tip');
      gateway.emit(sku, StorePurchaseStatus.purchased, 'tip');
      await _drain();
      expect(settings.deliveries, 1);
      expect(gateway.completions, ['key:tip']);
    },
  );

  test(
    'Play retries acknowledgement and queries owned purchases on resume',
    () async {
      final gateway = _FakeGateway()..failCompletion = true;
      final settings = _RecordingSettings();
      final controller = await _controller(gateway, settings: settings);
      addTearDown(controller.dispose);
      addTearDown(gateway.close);
      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.purchased,
        'ads',
      );
      await _drain();
      gateway.failCompletion = false;
      var queries = 0;
      gateway.onRestore = () async => queries++;
      await controller.refreshEntitlement();
      expect(queries, 1);
      expect(gateway.completions, ['key:ads', 'key:ads']);
      expect(settings.deliveries, 1);
    },
  );

  test(
    'stream error releases the sheet and preserves pending products',
    () async {
      final gateway = _FakeGateway();
      final controller = await _controller(gateway);
      addTearDown(controller.dispose);
      addTearDown(gateway.close);
      final pending = PurchaseProductIds.supportSmall;
      gateway.emit(
        pending,
        StorePurchaseStatus.pending,
        'pending',
        complete: false,
      );
      await _drain();
      await controller.purchase(PurchaseProductIds.removeAds);
      gateway.updates.addError(StateError('stream failed'));
      expect(controller.canPurchase(pending), isFalse);
      expect(controller.canPurchase(PurchaseProductIds.supportMedium), isTrue);
      var queries = 0;
      gateway.onRestore = () async => queries++;
      await controller.purchase(PurchaseProductIds.supportMedium);
      expect(queries, 1);
    },
  );

  for (final adRemoval in [true, false]) {
    test(
      'StoreKit finishes a refund before repurchase (ads: $adRemoval)',
      () async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final sku = adRemoval
            ? PurchaseProductIds.removeAds
            : PurchaseProductIds.supportSmall;
        final gateway = _FakeGateway()
          ..restoreListsAllOwned = false
          ..ownedTip = sku
          ..tipVerification = TipVerification.revoked;
        final settings = _RecordingSettings()
          ..purchaseSettings = PurchaseSettings(adRemovalPurchased: adRemoval);
        final controller = await _controller(gateway, settings: settings);
        addTearDown(controller.dispose);
        addTearDown(gateway.close);
        gateway.entitlement = AdRemovalEntitlement.revoked;
        settings.fail = adRemoval;
        gateway.emit(sku, StorePurchaseStatus.purchased, 'refunded');
        await _drain();
        if (adRemoval) {
          expect(gateway.completions, isEmpty);
          expect(controller.isAdRemovalPurchased, isTrue);
          settings.fail = false;
          await controller.refreshEntitlement();
          expect(controller.message, PurchaseMessages.adRemovalRevoked);
        }
        expect(controller.message, isNot(PurchaseMessages.thankYou));
        gateway.emit(sku, StorePurchaseStatus.purchased, 'refunded');
        await _drain();
        expect(gateway.completions, ['key:refunded']);
        if (adRemoval) {
          expect(controller.message, PurchaseMessages.adRemovalRevoked);
        }
        expect(settings.deliveries, 0);
        expect(settings.purchaseSettings.adRemovalPurchased, isFalse);
        expect(controller.isAdRemovalPurchased, isFalse);

        await controller.purchase(sku);
        expect(gateway.purchases, ['$sku:${!adRemoval}']);
        gateway.entitlement = AdRemovalEntitlement.owned;
        gateway.tipVerification = TipVerification.verified;
        gateway.emit(sku, StorePurchaseStatus.purchased, 'new');
        await _drain();
        expect(settings.purchaseSettings.processedTransactionIds, {
          'purchase:new',
        });
        expect(gateway.completions, ['key:refunded', 'key:new']);
        expect(controller.isAdRemovalPurchased, adRemoval);
      },
    );
  }

  test('a refund of ad removal finished this run still revokes it', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final gateway = _FakeGateway()..restoreListsAllOwned = false;
    final settings = _RecordingSettings();
    final controller = await _controller(gateway, settings: settings);
    addTearDown(controller.dispose);
    addTearDown(gateway.close);
    gateway.entitlement = AdRemovalEntitlement.owned;
    gateway.emit(
      PurchaseProductIds.removeAds,
      StorePurchaseStatus.purchased,
      'paid',
    );
    await _drain();
    expect(controller.isAdRemovalPurchased, isTrue);
    expect(gateway.completions, ['key:paid']);
    gateway.entitlement = AdRemovalEntitlement.revoked;
    gateway.emit(
      PurchaseProductIds.removeAds,
      StorePurchaseStatus.purchased,
      'paid',
    );
    await _drain();
    expect(controller.isAdRemovalPurchased, isFalse);
    expect(controller.message, PurchaseMessages.adRemovalRevoked);
    expect(gateway.completions, ['key:paid']);
  });

  test(
    'a refund of a purchase finished earlier does not block repurchase',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final gateway = _FakeGateway()
        ..restoreListsAllOwned = false
        ..tipVerification = TipVerification.missing;
      final settings = _RecordingSettings()
        ..purchaseSettings = PurchaseSettings(adRemovalPurchased: true);
      final controller = await _controller(gateway, settings: settings);
      addTearDown(controller.dispose);
      addTearDown(gateway.close);
      gateway.entitlement = AdRemovalEntitlement.revoked;
      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.purchased,
        'earlier',
      );
      await _drain();
      expect(settings.purchaseSettings.adRemovalPurchased, isFalse);
      expect(controller.message, PurchaseMessages.adRemovalRevoked);
      expect(gateway.completions, isEmpty);
      await controller.purchase(PurchaseProductIds.removeAds);
      expect(gateway.buyCalls, 1);
    },
  );
  test('a refund clears a saved grant when the summary is unknown', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final gateway = _FakeGateway()
      ..restoreListsAllOwned = false
      ..tipVerification = TipVerification.revoked;
    final settings = _RecordingSettings()
      ..purchaseSettings = PurchaseSettings(adRemovalPurchased: true);
    final controller = await _controller(gateway, settings: settings);
    addTearDown(controller.dispose);
    addTearDown(gateway.close);
    gateway.entitlement = AdRemovalEntitlement.unknown;
    gateway.emit(
      PurchaseProductIds.removeAds,
      StorePurchaseStatus.purchased,
      'refunded',
    );
    await _drain();
    expect(settings.purchaseSettings.adRemovalPurchased, isFalse);
    expect(controller.isAdRemovalPurchased, isFalse);
    expect(gateway.completions, ['key:refunded']);
    expect(settings.deliveries, 0);
  });
  test(
    'a refunded ad removal settles even when the summary is unknown',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final gateway = _FakeGateway()
        ..restoreListsAllOwned = false
        ..tipVerification = TipVerification.revoked;
      final settings = _RecordingSettings();
      final controller = await _controller(gateway, settings: settings);
      addTearDown(controller.dispose);
      addTearDown(gateway.close);
      gateway.entitlement = AdRemovalEntitlement.unknown;
      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.purchased,
        'refunded',
      );
      await _drain();
      expect(gateway.completions, ['key:refunded']);
      expect(settings.deliveries, 0);
      expect(controller.isAdRemovalPurchased, isFalse);
      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.purchased,
        'refunded',
      );
      await _drain();
      expect(gateway.completions, ['key:refunded']);
      await controller.purchase(PurchaseProductIds.removeAds);
      expect(gateway.buyCalls, 1);
    },
  );
  test('an older ad-removal refund does not finish a new payment', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final gateway = _FakeGateway()
      ..restoreListsAllOwned = false
      ..tipVerification = TipVerification.verified;
    final settings = _RecordingSettings();
    final controller = await _controller(gateway, settings: settings);
    addTearDown(controller.dispose);
    addTearDown(gateway.close);
    gateway.entitlement = AdRemovalEntitlement.revoked;
    gateway.emit(
      PurchaseProductIds.removeAds,
      StorePurchaseStatus.purchased,
      'new',
    );
    await _drain();
    expect(gateway.completions, isEmpty);
    expect(settings.deliveries, 0);
    gateway.entitlement = AdRemovalEntitlement.owned;
    gateway.emit(
      PurchaseProductIds.removeAds,
      StorePurchaseStatus.purchased,
      'new',
    );
    await _drain();
    expect(gateway.completions, ['key:new']);
    expect(controller.isAdRemovalPurchased, isTrue);
  });
  for (final retry in ['repurchase', 'foreground', 'replay']) {
    test('StoreKit retries finish on $retry without thanking twice', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final gateway = _FakeGateway()..restoreListsAllOwned = false;
      final settings = _RecordingSettings();
      final controller = await _controller(gateway, settings: settings);
      addTearDown(controller.dispose);
      addTearDown(gateway.close);
      final sku = PurchaseProductIds.supportSmall;
      await controller.purchase(sku);
      gateway.failCompletion = true;
      gateway.ownedTip = sku;
      gateway.emit(sku, StorePurchaseStatus.purchased, 'tip');
      await _drain();
      expect(controller.message, PurchaseMessages.purchaseFailed);
      expect(settings.deliveries, 1);
      var repeatedThanks = false;
      controller.addListener(() {
        if (controller.message == PurchaseMessages.thankYou) {
          repeatedThanks = true;
        }
      });
      gateway.failCompletion = false;
      if (retry == 'foreground') await controller.refreshEntitlement();
      if (retry == 'replay') {
        gateway.emit(sku, StorePurchaseStatus.purchased, 'tip');
        await _drain();
      }
      if (retry != 'repurchase') expect(gateway.completions.length, 2);
      await controller.purchase(sku);
      expect(gateway.completions, ['key:tip', 'key:tip']);
      expect(gateway.buyCalls, 2);
      expect(gateway.purchases, ['$sku:true', '$sku:true']);
      expect(settings.deliveries, 1);
      expect(repeatedThanks, isFalse);
    });
  }

  test(
    'Play consumes an acknowledged auto-consume failure on restore',
    () async {
      final gateway = _FakeGateway();
      final settings = _RecordingSettings();
      final controller = await _controller(gateway, settings: settings);
      addTearDown(controller.dispose);
      addTearDown(gateway.close);
      final sku = PurchaseProductIds.supportSmall;
      await controller.purchase(sku);
      gateway.ownedTip = sku;
      gateway.emit(
        sku,
        StorePurchaseStatus.purchased,
        'tip',
        autoConsumeFailed: true,
      );
      await _drain();
      expect(controller.message, PurchaseMessages.thankYou);
      expect(gateway.completions, ['key:tip']);
      expect(gateway.consumptions, isEmpty);
      var repeatedThanks = false;
      controller.addListener(() {
        if (controller.message == PurchaseMessages.thankYou) {
          repeatedThanks = true;
        }
      });
      gateway.restoreResult = const StoreRestoreResult.success();
      gateway.onRestore = () async => gateway.emit(
        sku,
        StorePurchaseStatus.restored,
        'tip',
        complete: false,
      );
      await controller.restorePurchases();
      expect(gateway.consumptions, ['key:tip']);
      expect(repeatedThanks, isFalse);
      expect(settings.deliveries, 1);
      await controller.purchase(sku);
      expect(gateway.buyCalls, 2);
      expect(gateway.purchases, ['$sku:true', '$sku:true']);
    },
  );

  test('iOS uses App Store tip IDs and buys tips as consumables', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const tips = ['tip_small', 'tip_medium', 'tip_large'];
    expect(PurchaseProductIds.support, tips);
    expect(PurchaseProductIds.all, {'remove_ads', ...tips});

    final gateway = _FakeGateway()..restoreListsAllOwned = false;
    addTearDown(gateway.close);
    final controller = await _controller(gateway);
    addTearDown(controller.dispose);

    await controller.purchase(PurchaseProductIds.supportSmall);
    expect(gateway.purchases, ['tip_small:true']);
  });

  test('Android keeps the existing Google Play product IDs', () {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    const tips = ['support_small', 'support_medium', 'support_large'];
    expect(PurchaseProductIds.support, tips);
    expect(PurchaseProductIds.all, {'remove_ads', ...tips});
  });

  test(
    'iOS gateway maps native sync success, cancellation and failure',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      const channel = MethodChannel('pdfnoapp/entitlements');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final gateway = StorePurchaseGateway();

      for (final synced in [true, false, null]) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'sync');
          if (synced == null) throw PlatformException(code: 'sync_failed');
          return synced;
        });
        final result = await gateway.restorePurchases();
        expect(result.succeeded, synced == true);
        expect(result.canceled, synced == false);
      }
    },
  );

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
      expect(controller.message, PurchaseMessages.pending);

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
      expect(controller.message, PurchaseMessages.adRemovalEnabled);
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
      expect(controller.message, PurchaseMessages.canceled);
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
      expect(controller.message, PurchaseMessages.canceled);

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
      expect(controller.message, PurchaseMessages.thankYou);
      expect(gateway.consumptions, ['key:tip-1']);
      expect(controller.isAdRemovalPurchased, isFalse);

      await controller.purchase(PurchaseProductIds.supportSmall);
      gateway.emit(
        PurchaseProductIds.supportSmall,
        StorePurchaseStatus.purchased,
        'tip-2',
      );
      await _drain();
      expect(gateway.purchases, ['support_small:true', 'support_small:true']);
      expect(gateway.consumptions, ['key:tip-1', 'key:tip-2']);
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
      expect(controller.message, PurchaseMessages.tipsCannotBeRestored);
    },
  );

  test(
    'StoreKit-style restore never runs at launch and never revokes',
    () async {
      var restoreCalls = 0;
      final gateway = _FakeGateway()
        ..restoreListsAllOwned = false
        ..restoreResult = const StoreRestoreResult.success()
        ..entitlement = AdRemovalEntitlement.owned
        ..onRestore = () async => restoreCalls++;
      final settings = InMemorySettingsStore()
        ..purchaseSettings = PurchaseSettings(adRemovalPurchased: true);
      final controller = await _controller(gateway, settings: settings);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });
      expect(restoreCalls, 0);
      expect(gateway.entitlementChecks, 1);

      await controller.restorePurchases();
      expect(restoreCalls, 1);
      expect(controller.isAdRemovalPurchased, isTrue);
      expect(controller.message, PurchaseMessages.adRemovalActive);
    },
  );

  group('StoreKit 2 entitlement check (iOS)', () {
    Future<(PurchaseController, _FakeGateway)> start({
      required bool owned,
      required AdRemovalEntitlement entitlement,
      InMemorySettingsStore? settings,
    }) async {
      final gateway = _FakeGateway()
        ..restoreListsAllOwned = false
        ..entitlement = entitlement;
      final store = settings ?? InMemorySettingsStore();
      store.purchaseSettings = PurchaseSettings(adRemovalPurchased: owned);
      final controller = await _controller(gateway, settings: store);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });
      return (controller, gateway);
    }

    for (final (name, initiallyOwned, entitlement, expected) in [
      (
        'unverified new purchase leaves ads enabled',
        false,
        AdRemovalEntitlement.unknown,
        false,
      ),
      (
        'verified purchase grants ad removal',
        false,
        AdRemovalEntitlement.owned,
        true,
      ),
      (
        'transient unknown keeps an existing verified grant',
        true,
        AdRemovalEntitlement.unknown,
        true,
      ),
    ]) {
      test(name, () async {
        final settings = InMemorySettingsStore();
        final (controller, gateway) = await start(
          owned: initiallyOwned,
          entitlement: initiallyOwned
              ? AdRemovalEntitlement.owned
              : AdRemovalEntitlement.notFound,
          settings: settings,
        );
        final observed = <bool>[];
        controller.adsRemoved.addListener(
          () => observed.add(controller.adsRemoved.value),
        );
        gateway.entitlement = entitlement;
        gateway.emit(
          PurchaseProductIds.removeAds,
          StorePurchaseStatus.purchased,
          'ad',
        );
        await _drain();

        expect(controller.isAdRemovalPurchased, expected);
        expect(
          (await settings.loadPurchaseSettings()).adRemovalPurchased,
          expected,
        );
        expect(observed, everyElement(expected));
      });
    }

    test('a pending tip disables only that product', () async {
      final (controller, gateway) = await start(
        owned: false,
        entitlement: AdRemovalEntitlement.notFound,
      );
      final tip = PurchaseProductIds.supportSmall;
      await controller.purchase(tip);
      expect(controller.canPurchase(PurchaseProductIds.removeAds), isFalse);
      gateway.emit(tip, StorePurchaseStatus.pending, 'tip', complete: false);
      await _drain();
      expect(controller.canPurchase(tip), isFalse);
      expect(controller.canPurchase(PurchaseProductIds.removeAds), isTrue);
      expect(controller.canPurchase(PurchaseProductIds.supportMedium), isTrue);

      await controller.purchase(PurchaseProductIds.removeAds);
      gateway.emit('', StorePurchaseStatus.canceled, 'cancel');
      await _drain();
      expect(controller.canPurchase(tip), isFalse);
      gateway.emit(tip, StorePurchaseStatus.purchased, 'tip');
      await _drain();
      expect(controller.canPurchase(tip), isTrue);
    });
    test('a refund reported at launch removes the entitlement', () async {
      final settings = InMemorySettingsStore();
      final (controller, _) = await start(
        owned: true,
        entitlement: AdRemovalEntitlement.revoked,
        settings: settings,
      );
      expect(controller.isAdRemovalPurchased, isFalse);
      expect(
        (await settings.loadPurchaseSettings()).adRemovalPurchased,
        isFalse,
      );
      expect(controller.message, PurchaseMessages.adRemovalRevoked);
    });

    test(
      'manual restore checks the entitlement after successful sync',
      () async {
        final (controller, gateway) = await start(
          owned: false,
          entitlement: AdRemovalEntitlement.notFound,
        );
        gateway.restoreResult = const StoreRestoreResult.success();
        gateway.onRestore = () async {
          expect(gateway.entitlementChecks, 1);
          gateway.entitlement = AdRemovalEntitlement.owned;
        };

        await controller.restorePurchases();
        expect(gateway.entitlementChecks, 2);
        expect(controller.isAdRemovalPurchased, isTrue);
      },
    );

    test(
      'cancellation, sync failure and empty entitlement are distinct',
      () async {
        final (controller, gateway) = await start(
          owned: false,
          entitlement: adRemovalEntitlementFromSummary({
            'active': false,
            'revoked': false,
            'unverified': false,
          }),
        );
        gateway.restoreResult = const StoreRestoreResult.canceled();
        await controller.restorePurchases();
        expect(controller.message, PurchaseMessages.restoreCanceled);

        gateway.restoreResult = const StoreRestoreResult.failure();
        await controller.restorePurchases();
        expect(controller.message, PurchaseMessages.restoreFailed);
        expect(gateway.entitlementChecks, 1);

        gateway.restoreResult = const StoreRestoreResult.success();
        await controller.restorePurchases();
        expect(controller.message, PurchaseMessages.noAdRemovalToRestore);
        expect(gateway.entitlementChecks, 2);

        gateway.entitlement = AdRemovalEntitlement.unknown;
        await controller.restorePurchases();
        expect(controller.message, PurchaseMessages.restoreFailed);
      },
    );

    test('Restore retries an unknown paid entitlement after sync', () async {
      final (controller, gateway) = await start(
        owned: false,
        entitlement: AdRemovalEntitlement.unknown,
      );
      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.purchased,
        'ads',
      );
      await _drain();
      expect(gateway.completions, isEmpty);
      gateway.restoreResult = const StoreRestoreResult.success();
      gateway.entitlement = AdRemovalEntitlement.owned;
      await controller.restorePurchases();
      expect(controller.isAdRemovalPurchased, isTrue);
      expect(gateway.completions, ['key:ads']);
    });

    test('Restore preserves a saved grant on notFound and reports a failed revocation write', () async {
      final settings = _RecordingSettings();
      final (controller, gateway) = await start(
        owned: true,
        entitlement: AdRemovalEntitlement.notFound,
        settings: settings,
      );
      gateway.restoreResult = const StoreRestoreResult.success();
      await controller.restorePurchases();
      expect(controller.message, PurchaseMessages.adRemovalActive);
      expect(controller.isAdRemovalPurchased, isTrue);
      gateway.entitlement = AdRemovalEntitlement.revoked;
      settings.fail = true;
      await controller.restorePurchases();
      expect(controller.message, PurchaseMessages.restoreFailed);
      expect(controller.isAdRemovalPurchased, isTrue);
    });

    test(
      'a restored consumable does not suppress the entitlement check',
      () async {
        final (controller, gateway) = await start(
          owned: false,
          entitlement: AdRemovalEntitlement.notFound,
        );
        gateway.restoreResult = const StoreRestoreResult.success();
        gateway.entitlement = AdRemovalEntitlement.owned;
        gateway.onRestore = () async => gateway.emit(
          PurchaseProductIds.supportSmall,
          StorePurchaseStatus.restored,
          'tip',
        );
        await controller.restorePurchases();
        expect(controller.message, PurchaseMessages.adRemovalActive);
        expect(controller.isAdRemovalPurchased, isTrue);
        expect(gateway.completions, isEmpty);
      },
    );

    test('an owned entitlement at launch is applied', () async {
      final (controller, _) = await start(
        owned: false,
        entitlement: AdRemovalEntitlement.owned,
      );
      expect(controller.isAdRemovalPurchased, isTrue);
    });

    test(
      'offline, errors and verification failures keep the entitlement',
      () async {
        final settings = InMemorySettingsStore();
        final (controller, gateway) = await start(
          owned: true,
          entitlement: adRemovalEntitlementFromSummary({
            'active': false,
            'revoked': false,
            'unverified': false,
          }),
          settings: settings,
        );
        expect(controller.isAdRemovalPurchased, isTrue);
        expect(
          (await settings.loadPurchaseSettings()).adRemovalPurchased,
          isTrue,
        );

        gateway.entitlement = adRemovalEntitlementFromSummary({
          'active': false,
          'revoked': true,
          'unverified': true,
        });
        expect(
          await controller.refreshEntitlement(),
          AdRemovalEntitlement.unknown,
        );
        expect(controller.isAdRemovalPurchased, isTrue);
        expect(
          (await settings.loadPurchaseSettings()).adRemovalPurchased,
          isTrue,
        );

        gateway.onEntitlementCheck = () async => throw StateError('offline');
        expect(
          await controller.refreshEntitlement(),
          AdRemovalEntitlement.unknown,
        );
        expect(controller.isAdRemovalPurchased, isTrue);
        expect(
          (await settings.loadPurchaseSettings()).adRemovalPurchased,
          isTrue,
        );
      },
    );

    test(
      'returning to the foreground re-checks and applies a refund',
      () async {
        final settings = InMemorySettingsStore();
        final (controller, gateway) = await start(
          owned: true,
          entitlement: AdRemovalEntitlement.owned,
          settings: settings,
        );
        expect(controller.isAdRemovalPurchased, isTrue);

        gateway.entitlement = AdRemovalEntitlement.revoked;
        await controller.refreshEntitlement();
        expect(controller.isAdRemovalPurchased, isFalse);
        expect(
          (await settings.loadPurchaseSettings()).adRemovalPurchased,
          isFalse,
        );
      },
    );

    test('concurrent checks share one store query', () async {
      final (controller, gateway) = await start(
        owned: true,
        entitlement: AdRemovalEntitlement.owned,
      );
      final checksBefore = gateway.entitlementChecks;
      final gate = Completer<void>();
      gateway.onEntitlementCheck = () => gate.future;
      final first = controller.refreshEntitlement();
      final second = controller.refreshEntitlement();
      gate.complete();
      await Future.wait([first, second]);
      expect(gateway.entitlementChecks, checksBefore + 1);
    });

    test('an ad-removal update triggers a re-check', () async {
      final (controller, gateway) = await start(
        owned: true,
        entitlement: AdRemovalEntitlement.owned,
      );
      final checksBefore = gateway.entitlementChecks;
      gateway.entitlement = AdRemovalEntitlement.revoked;
      gateway.updates.add(
        const StorePurchaseUpdate(
          productId: PurchaseProductIds.removeAds,
          status: StorePurchaseStatus.purchased,
          transactionKey: 'purchase:refunded',
          persistentTransactionId: 'purchase:refunded',
          pendingCompletePurchase: false,
        ),
      );
      await _drain();
      await _drain();
      expect(gateway.entitlementChecks, greaterThan(checksBefore));
      expect(controller.isAdRemovalPurchased, isFalse);
    });

    test('android never uses the StoreKit check', () async {
      final gateway = _FakeGateway()
        ..entitlement = AdRemovalEntitlement.revoked;
      final controller = await _controller(gateway);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });
      expect(gateway.entitlementChecks, 0);
      expect(
        await controller.refreshEntitlement(),
        AdRemovalEntitlement.unknown,
      );
    });
  });

  test('disposing before settings load does not touch the notifier', () async {
    final gateway = _FakeGateway();
    final controller = PurchaseController(
      gateway: gateway,
      settings: InMemorySettingsStore()
        ..purchaseSettings = PurchaseSettings(adRemovalPurchased: true),
    );
    final init = controller.initialize();
    controller.dispose();
    await init;
    await gateway.close();
  });

  group('StoreKit 2 summary mapping', () {
    test('only a positive revocation with nothing else counts as revoked', () {
      expect(
        adRemovalEntitlementFromSummary(null),
        AdRemovalEntitlement.unknown,
      );
      expect(adRemovalEntitlementFromSummary({}), AdRemovalEntitlement.unknown);
      expect(
        adRemovalEntitlementFromSummary({'active': true, 'revoked': true}),
        AdRemovalEntitlement.owned,
      );
      expect(
        adRemovalEntitlementFromSummary({'revoked': true, 'unverified': true}),
        AdRemovalEntitlement.unknown,
      );
      expect(
        adRemovalEntitlementFromSummary({'revoked': true}),
        AdRemovalEntitlement.revoked,
      );
    });
  });

  test(
    'restored ad removal is kept and an unconsumed Play tip is consumed',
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
      expect(controller.message, PurchaseMessages.adRemovalRestored);
      // Google Play only reports a tip on restore when it was paid but never
      // consumed; it is consumed (not just acknowledged) so it can be bought
      // again. StoreKit tips are covered by 'StoreKit restored tips are never
      // consumed'.
      expect(gateway.completions, ['key:restore-ad']);
      expect(gateway.consumptions, ['key:restore-tip']);
      expect(
        (await controller.settings.loadPurchaseSettings())
            .processedTransactionIds,
        {'purchase:restore-ad', 'purchase:restore-tip'},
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
      expect(gateway.consumptions, ['key:old-tip']);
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

  group('Google Play leftover support payments', () {
    test('a paid but unconsumed tip is thanked once and consumed', () async {
      final gateway = _FakeGateway();
      final settings = InMemorySettingsStore();
      final controller = await _controller(gateway, settings: settings);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });

      gateway.emit(
        PurchaseProductIds.supportSmall,
        StorePurchaseStatus.restored,
        'late-tip',
      );
      gateway.emit(
        PurchaseProductIds.supportSmall,
        StorePurchaseStatus.restored,
        'late-tip',
      );
      await _drain();
      expect(controller.message, PurchaseMessages.thankYou);
      expect(gateway.consumptions, ['key:late-tip']);
      expect(gateway.completions, isEmpty);
      expect(controller.isAdRemovalPurchased, isFalse);
      expect((await settings.loadPurchaseSettings()).processedTransactionIds, {
        'purchase:late-tip',
      });
    });

    test(
      'an already thanked tip is consumed without a second thanks',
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
          PurchaseProductIds.supportMedium,
          StorePurchaseStatus.restored,
          'old-tip',
          complete: false,
        );
        await _drain();
        expect(gateway.consumptions, ['key:old-tip']);
        expect(controller.message, isNot(PurchaseMessages.thankYou));
      },
    );

    test('a failed consumption is retried on resume', () async {
      final gateway = _FakeGateway()..failConsumption = true;
      final controller = await _controller(gateway);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });

      gateway.emit(
        PurchaseProductIds.supportLarge,
        StorePurchaseStatus.restored,
        'stuck-tip',
      );
      await _drain();
      expect(gateway.consumptions, isEmpty);
      gateway.failConsumption = false;
      await controller.refreshEntitlement();
      expect(gateway.consumptions, ['key:stuck-tip']);
    });

    test('StoreKit restored tips are never consumed', () async {
      final gateway = _FakeGateway()..restoreListsAllOwned = false;
      final controller = await _controller(gateway);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });

      gateway.emit(
        PurchaseProductIds.supportSmall,
        StorePurchaseStatus.restored,
        'ios-tip',
      );
      await _drain();
      expect(gateway.consumptions, isEmpty);
      expect(controller.message, isNot(PurchaseMessages.thankYou));
    });
  });

  group('Google Play pending purchases', () {
    GooglePlayPurchaseDetails playPurchase(PurchaseStateWrapper state) =>
        GooglePlayPurchaseDetails.fromPurchase(
          PurchaseWrapper(
            orderId: 'GPA.0000',
            packageName: 'jp.pdfnoapp.app',
            purchaseTime: 0,
            purchaseToken: 'token',
            signature: 'sig',
            products: const [PurchaseProductIds.removeAds],
            isAutoRenewing: false,
            originalJson: '{}',
            isAcknowledged: false,
            purchaseState: state,
          ),
        ).single..status = PurchaseStatus.restored;

    test('a purchase awaiting payment is recognised as pending', () {
      expect(
        isPlayPendingPurchase(playPurchase(PurchaseStateWrapper.pending)),
        isTrue,
      );
      expect(
        isPlayPendingPurchase(playPurchase(PurchaseStateWrapper.purchased)),
        isFalse,
      );
    });

    test('a pending ad removal grants nothing and is not completed', () async {
      final gateway = _FakeGateway();
      final controller = await _controller(gateway);
      addTearDown(() async {
        controller.dispose();
        await gateway.close();
      });

      gateway.emit(
        PurchaseProductIds.removeAds,
        StorePurchaseStatus.pending,
        'unpaid',
        complete: false,
      );
      await _drain();
      expect(controller.isAdRemovalPurchased, isFalse);
      expect(gateway.completions, isEmpty);
      expect(gateway.consumptions, isEmpty);
    });
  });
}
