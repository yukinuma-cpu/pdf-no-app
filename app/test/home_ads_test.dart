import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/ads/ad_gateway.dart';
import 'package:pdf_no_app/ads/ads_controller.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/purchase/purchase_controller.dart';
import 'package:pdf_no_app/purchase/purchase_gateway.dart';
import 'package:pdf_no_app/ui/app.dart';

class _PurchaseGateway implements PurchaseGateway {
  final updates = StreamController<StorePurchaseUpdate>.broadcast(sync: true);

  @override
  bool get restoreListsAllOwned => false;

  @override
  Stream<StorePurchaseUpdate> get purchaseUpdates => updates.stream;

  @override
  Future<StoreProductQuery> queryProducts(Set<String> productIds) async =>
      StoreProductQuery(
        available: true,
        products: {
          for (final id in productIds)
            id: StoreProduct(id: id, title: id, price: r'$1'),
        },
      );

  @override
  Future<bool> buy({
    required String productId,
    required bool consumable,
  }) async => true;

  @override
  Future<StoreRestoreResult> restorePurchases() async =>
      const StoreRestoreResult.success();

  @override
  Future<void> completePurchase(StorePurchaseUpdate purchase) async {}

  void completeAdRemoval() {
    updates.add(
      const StorePurchaseUpdate(
        productId: PurchaseProductIds.removeAds,
        status: StorePurchaseStatus.purchased,
        transactionKey: 'ad-removal',
        pendingCompletePurchase: false,
      ),
    );
  }

  Future<void> close() => updates.close();
}

class _TestBanner implements LoadedAdBanner {
  _TestBanner(this.width);

  @override
  final int width;

  @override
  int get height => 50;

  bool disposed = false;

  @override
  Widget get widget => const SizedBox(
    key: Key('loaded-test-banner'),
    height: 50,
    child: ColoredBox(color: Color(0xFF00AA00)),
  );

  @override
  void dispose() => disposed = true;
}

class _AdsGateway implements AdsGateway {
  bool loadFails = false;
  int consentRequests = 0;
  int initializeCalls = 0;
  int loadCalls = 0;
  int cancelCalls = 0;
  final widths = <int>[];
  final banners = <_TestBanner>[];

  @override
  Future<AdsConsentResult> requestConsent() async {
    consentRequests++;
    return const AdsConsentResult(
      canRequestAds: true,
      privacyOptionsRequired: false,
    );
  }

  @override
  Future<AdsConsentResult> showPrivacyOptions() async => const AdsConsentResult(
    canRequestAds: true,
    privacyOptionsRequired: false,
  );

  @override
  Future<void> initialize() async {
    initializeCalls++;
  }

  @override
  void cancelBannerRequests() {
    cancelCalls++;
  }

  @override
  Future<LoadedAdBanner?> loadAdaptiveBanner(int width) async {
    loadCalls++;
    widths.add(width);
    if (loadFails) return null;
    final banner = _TestBanner(width);
    banners.add(banner);
    return banner;
  }
}

class _Fixture {
  _Fixture({
    required this.purchaseGateway,
    required this.purchases,
    required this.adsGateway,
    required this.ads,
    required this.settings,
  });

  final _PurchaseGateway purchaseGateway;
  final PurchaseController purchases;
  final _AdsGateway adsGateway;
  final AdsController ads;
  final InMemorySettingsStore settings;

  Future<void> dispose() async {
    ads.dispose();
    purchases.dispose();
    await purchaseGateway.close();
  }
}

Future<_Fixture> _fixture({
  bool adsRemoved = false,
  bool loadFails = false,
}) async {
  final purchaseGateway = _PurchaseGateway();
  final settings = InMemorySettingsStore()
    ..purchaseSettings = PurchaseSettings(adRemovalPurchased: adsRemoved);
  final purchases = PurchaseController(
    gateway: purchaseGateway,
    settings: settings,
  );
  await purchases.initialize();
  final adsGateway = _AdsGateway()..loadFails = loadFails;
  final ads = AdsController(purchases: purchases, gateway: adsGateway);
  return _Fixture(
    purchaseGateway: purchaseGateway,
    purchases: purchases,
    adsGateway: adsGateway,
    ads: ads,
    settings: settings,
  );
}

void main() {
  testWidgets('a stored ad-removal entitlement never initializes the ads SDK', (
    tester,
  ) async {
    final fixture = await _fixture(adsRemoved: true);
    addTearDown(fixture.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HomeAdSlot(controller: fixture.ads)),
      ),
    );
    await tester.pumpAndSettle();

    expect(fixture.adsGateway.consentRequests, 0);
    expect(fixture.adsGateway.initializeCalls, 0);
    expect(fixture.adsGateway.loadCalls, 0);
  });

  testWidgets('an unpurchased user sees the loaded banner slot', (
    tester,
  ) async {
    final fixture = await _fixture();
    addTearDown(fixture.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HomeAdSlot(controller: fixture.ads)),
      ),
    );
    await tester.pumpAndSettle();

    expect(fixture.adsGateway.consentRequests, 1);
    expect(fixture.adsGateway.initializeCalls, 1);
    expect(fixture.adsGateway.loadCalls, 1);
    expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);
  });

  testWidgets('purchasing ad removal immediately disposes the banner', (
    tester,
  ) async {
    final fixture = await _fixture();
    addTearDown(fixture.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HomeAdSlot(controller: fixture.ads)),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);

    fixture.purchaseGateway.completeAdRemoval();
    await tester.pumpAndSettle();

    expect(fixture.purchases.adsRemoved.value, isTrue);
    expect(find.byKey(const Key('loaded-test-banner')), findsNothing);
    expect(fixture.adsGateway.banners.single.disposed, isTrue);
    expect(fixture.adsGateway.cancelCalls, 1);
  });

  testWidgets('a failed banner request leaves no reserved slot', (
    tester,
  ) async {
    final fixture = await _fixture(loadFails: true);
    addTearDown(fixture.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: HomeAdSlot(controller: fixture.ads)),
      ),
    );
    await tester.pumpAndSettle();

    expect(fixture.adsGateway.loadCalls, 1);
    expect(find.byKey(const Key('loaded-test-banner')), findsNothing);
    expect(find.byType(Divider), findsNothing);
  });

  testWidgets('home banner and controls fit at 320dp with 1.3 text scale', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 480);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = await _fixture();
    addTearDown(fixture.dispose);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);

    await tester.pumpWidget(
      MaterialApp(
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.3)),
          child: child!,
        ),
        home: HomePage(
          services: AppServices(
            history: InMemoryHistoryRepository(),
            fileAccess: FakeFileAccess(),
            settings: fixture.settings,
            purchases: fixture.purchases,
            ads: fixture.ads,
          ),
          display: display,
          onDisplayChanged: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);
    expect(fixture.adsGateway.widths, [320]);
    expect(tester.takeException(), isNull);
  });
}
