import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/purchase/purchase_controller.dart';
import 'package:pdf_no_app/purchase/purchase_gateway.dart';
import 'package:pdf_no_app/purchase/purchase_page.dart';

class _FakeGateway implements PurchaseGateway {
  @override
  bool restoreListsAllOwned = true;
  AdRemovalEntitlement entitlement = AdRemovalEntitlement.unknown;
  int entitlementChecks = 0;
  Future<void> Function()? onEntitlementCheck;

  @override
  Future<TipVerification> verifyTip(StorePurchaseUpdate purchase) async =>
      TipVerification.verified;

  @override
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() async {
    entitlementChecks++;
    await onEntitlementCheck?.call();
    return entitlement;
  }

  final updates = StreamController<StorePurchaseUpdate>.broadcast(sync: true);
  final completed = <String>[];

  @override
  Stream<StorePurchaseUpdate> get purchaseUpdates => updates.stream;
  @override
  Future<StoreProductQuery> queryProducts(Set<String> ids) async =>
      StoreProductQuery(
        available: true,
        products: {
          for (final id in ids)
            id: StoreProduct(id: id, title: id, price: '¥250'),
        },
      );
  @override
  Future<bool> buy({
    required String productId,
    required bool consumable,
  }) async => true;
  @override
  Future<StoreRestoreResult> restorePurchases() async =>
      const StoreRestoreResult.failure();
  @override
  Future<void> completePurchase(StorePurchaseUpdate purchase) async {
    completed.add(purchase.transactionKey);
  }

  @override
  Future<void> consumePurchase(StorePurchaseUpdate purchase) async {}
}

void main() {
  for (final locale in const [Locale('en'), Locale('ja')]) {
    testWidgets('localized purchase page fits at 360dp ($locale)', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final gateway = _FakeGateway();
      final controller = (await tester.runAsync(() async {
        final created = PurchaseController(
          gateway: gateway,
          settings: InMemorySettingsStore(),
        );
        await created.initialize();
        return created;
      }))!;
      addTearDown(() async {
        controller.dispose();
        await gateway.updates.close();
      });
      await tester.pumpWidget(
        MaterialApp(
          locale: locale,
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: PurchasePage(controller: controller),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        find.text(
          locale.languageCode == 'ja' ? '広告削除と応援' : 'Ad removal and support',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    });
  }
  testWidgets('purchase page fits a narrow viewport and shows store prices', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final gateway = _FakeGateway();
    // Create and initialize the controller on the real clock: initialize()
    // awaits a zero-length timer and futures created in the fake-async zone,
    // which the widget test's fake clock never runs on its own.
    final controller = (await tester.runAsync(() async {
      final created = PurchaseController(
        gateway: gateway,
        settings: InMemorySettingsStore(),
      );
      await created.initialize();
      return created;
    }))!;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: PurchasePage(controller: controller),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('広告を削除'), findsWidgets);
    expect(find.text('広告を削除（¥250）'), findsOneWidget);
    // The page is a lazily built list: on a 320×480 screen with 130 % text the
    // support section starts below the fold, so scroll to it first.
    final scrollable = find.byType(Scrollable).first;
    await tester.scrollUntilVisible(
      find.text('購入を復元').last,
      200,
      scrollable: scrollable,
    );
    await tester.scrollUntilVisible(
      find.text('機能は増えません。開発の応援としてのお支払いです。'),
      200,
      scrollable: scrollable,
    );
    expect(find.text('応援する（チップ）'), findsOneWidget);
    expect(find.text('機能は増えません。開発の応援としてのお支払いです。'), findsOneWidget);
    expect(tester.takeException(), isNull);

    controller.dispose();
    await gateway.updates.close();
  });
}
