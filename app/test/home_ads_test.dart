import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/ads/ad_gateway.dart';
import 'package:pdf_no_app/ads/ads_controller.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/purchase/purchase_controller.dart';
import 'package:pdf_no_app/purchase/purchase_gateway.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/ui/workspace_view.dart';
import 'package:pdf_no_app/workspace/workspace.dart';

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

  @override
  Future<void> consumePurchase(StorePurchaseUpdate purchase) async {}

  @override
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() async =>
      AdRemovalEntitlement.unknown;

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
  _TestBanner(this.width, this.height);

  @override
  final int width;

  @override
  final int height;

  bool disposed = false;

  @override
  Widget get widget => SizedBox(
    key: const Key('loaded-test-banner'),
    height: height.toDouble(),
    child: const ColoredBox(color: Color(0xFF00AA00)),
  );

  @override
  void dispose() => disposed = true;
}

class _AdsGateway implements AdsGateway {
  bool loadFails = false;
  bool consentAllowed = true;
  int consentRequests = 0;
  int initializeCalls = 0;
  int loadCalls = 0;
  int heightCalls = 0;
  int cancelCalls = 0;
  Completer<LoadedAdBanner?>? pendingLoad;
  final widths = <int>[];
  final heightWidths = <int>[];
  final banners = <_TestBanner>[];

  int _heightForWidth(int width) => width > 800 ? 90 : 50;

  @override
  Future<AdsConsentResult> requestConsent() async {
    consentRequests++;
    return AdsConsentResult(
      canRequestAds: consentAllowed,
      privacyOptionsRequired: false,
    );
  }

  @override
  Future<AdsConsentResult> showPrivacyOptions() async => AdsConsentResult(
    canRequestAds: consentAllowed,
    privacyOptionsRequired: false,
  );

  @override
  Future<void> initialize() async {
    initializeCalls++;
  }

  @override
  void cancelBannerRequests() {
    cancelCalls++;
    if (pendingLoad case final pending?) {
      if (!pending.isCompleted) pending.complete(null);
      pendingLoad = null;
    }
  }

  @override
  Future<int?> getAnchoredAdaptiveBannerHeight(int width) async {
    heightCalls++;
    heightWidths.add(width);
    return _heightForWidth(width);
  }

  @override
  Future<LoadedAdBanner?> loadAdaptiveBanner(int width) async {
    loadCalls++;
    widths.add(width);
    final pending = pendingLoad;
    if (pending != null) return pending.future;
    if (loadFails) return null;
    final banner = _TestBanner(width, _heightForWidth(width));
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
  bool consentAllowed = true,
}) async {
  final purchaseGateway = _PurchaseGateway();
  final settings = InMemorySettingsStore()
    ..purchaseSettings = PurchaseSettings(adRemovalPurchased: adsRemoved);
  final purchases = PurchaseController(
    gateway: purchaseGateway,
    settings: settings,
  );
  await purchases.initialize();
  final adsGateway = _AdsGateway()
    ..loadFails = loadFails
    ..consentAllowed = consentAllowed;
  final ads = AdsController(purchases: purchases, gateway: adsGateway);
  return _Fixture(
    purchaseGateway: purchaseGateway,
    purchases: purchases,
    adsGateway: adsGateway,
    ads: ads,
    settings: settings,
  );
}

Widget _home(_Fixture fixture, ValueNotifier<DisplaySettings> display) =>
    MaterialApp(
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
    );

void main() {
  testWidgets('a stored ad-removal entitlement never initializes the ads SDK', (
    tester,
  ) async {
    final fixture = await _fixture(adsRemoved: true);
    addTearDown(fixture.dispose);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);

    await tester.pumpWidget(_home(fixture, display));
    await tester.pumpAndSettle();

    expect(fixture.adsGateway.consentRequests, 0);
    expect(fixture.adsGateway.initializeCalls, 0);
    expect(fixture.adsGateway.loadCalls, 0);
    expect(tester.getSize(find.byType(HomeAdSlot)), Size.zero);
  });

  testWidgets('AppBar remains fixed while the banner loads and after failure', (
    tester,
  ) async {
    final fixture = await _fixture();
    addTearDown(fixture.dispose);
    final pending = Completer<LoadedAdBanner?>();
    fixture.adsGateway.pendingLoad = pending;
    addTearDown(tester.view.resetPhysicalSize);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);

    await tester.pumpWidget(_home(fixture, display));
    await tester.pumpAndSettle();
    final beforeLoad = tester.getTopLeft(find.byType(AppBar));
    final reservedSize = tester.getSize(find.byType(HomeAdSlot));
    expect(reservedSize.height, 59);
    expect(find.byKey(const Key('loaded-test-banner')), findsNothing);

    pending.complete(_TestBanner(fixture.adsGateway.heightWidths.single, 50));
    await tester.pumpAndSettle();
    final afterLoad = tester.getTopLeft(find.byType(AppBar));
    expect(afterLoad, beforeLoad);
    expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);

    fixture.adsGateway.loadFails = true;
    fixture.adsGateway.pendingLoad = null;
    // 360x600 logical at the default 3x ratio: a real phone width (700
    // physical was 233dp, narrower than any phone, and overflowed the AppBar).
    tester.view.physicalSize = const Size(1080, 1800);
    await tester.pump();
    await tester.pumpAndSettle();
    expect(tester.getTopLeft(find.byType(AppBar)), beforeLoad);
    expect(tester.getSize(find.byType(HomeAdSlot)).height, reservedSize.height);
    expect(find.byKey(const Key('loaded-test-banner')), findsNothing);
  });

  testWidgets('a failed banner request keeps the reserved adaptive slot', (
    tester,
  ) async {
    final fixture = await _fixture(loadFails: true);
    addTearDown(fixture.dispose);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);

    await tester.pumpWidget(_home(fixture, display));
    await tester.pumpAndSettle();

    expect(fixture.adsGateway.heightCalls, 1);
    expect(fixture.adsGateway.loadCalls, 1);
    expect(tester.getSize(find.byType(HomeAdSlot)).height, 59);
    expect(find.byType(Divider), findsOneWidget);
    expect(find.byKey(const Key('loaded-test-banner')), findsNothing);
  });

  testWidgets('ad removal removes the slot and moves the AppBar to the top', (
    tester,
  ) async {
    final fixture = await _fixture();
    addTearDown(fixture.dispose);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);

    await tester.pumpWidget(_home(fixture, display));
    await tester.pumpAndSettle();
    final appBarBefore = tester.getTopLeft(find.byType(AppBar));
    expect(tester.getSize(find.byType(HomeAdSlot)).height, 59);

    fixture.purchaseGateway.completeAdRemoval();
    await tester.pumpAndSettle();

    expect(fixture.purchases.adsRemoved.value, isTrue);
    expect(fixture.adsGateway.banners.single.disposed, isTrue);
    expect(fixture.adsGateway.cancelCalls, 1);
    expect(find.byType(Divider), findsNothing);
    expect(tester.getSize(find.byType(HomeAdSlot)), Size.zero);
    expect(
      tester.getTopLeft(find.byType(AppBar)).dy,
      lessThan(appBarBefore.dy),
    );
  });

  testWidgets('consent denying ads leaves no slot or banner request', (
    tester,
  ) async {
    final fixture = await _fixture(consentAllowed: false);
    addTearDown(fixture.dispose);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);

    await tester.pumpWidget(_home(fixture, display));
    await tester.pumpAndSettle();

    expect(fixture.adsGateway.consentRequests, 1);
    expect(fixture.adsGateway.initializeCalls, 0);
    expect(fixture.adsGateway.heightCalls, 0);
    expect(fixture.adsGateway.loadCalls, 0);
    expect(tester.getSize(find.byType(HomeAdSlot)), Size.zero);
    expect(find.byType(Divider), findsNothing);
  });

  testWidgets('banner fits phone and tablet sizes in both orientations', (
    tester,
  ) async {
    final sizes = [
      const Size(360, 640),
      const Size(640, 360),
      const Size(1024, 1366),
      const Size(1366, 1024),
    ];
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final fixture = await _fixture();
    addTearDown(fixture.dispose);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);

    for (final size in sizes) {
      tester.view.physicalSize = size;
      await tester.pumpWidget(_home(fixture, display));
      await tester.pumpAndSettle();

      final banner = tester.getRect(
        find.byKey(const Key('loaded-test-banner')),
      );
      expect(banner.left, greaterThanOrEqualTo(0));
      expect(banner.top, greaterThanOrEqualTo(0));
      expect(banner.right, lessThanOrEqualTo(size.width));
      expect(banner.bottom, lessThanOrEqualTo(size.height));
      expect(tester.takeException(), isNull);
    }

    expect(fixture.adsGateway.heightCalls, sizes.length);
    expect(fixture.adsGateway.loadCalls, sizes.length);
    expect(fixture.adsGateway.heightWidths.toSet(), {360, 640, 1024, 1366});
  });

  testWidgets('home banner fits at 320dp with 1.3 text scale', (tester) async {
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
    expect(fixture.adsGateway.heightWidths, [320]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('workspace does not contain a home ad slot', (tester) async {
    final fixture = await _fixture();
    addTearDown(fixture.dispose);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);
    final services = AppServices(
      history: InMemoryHistoryRepository(),
      fileAccess: FakeFileAccess(),
      settings: fixture.settings,
      purchases: fixture.purchases,
      ads: fixture.ads,
    );

    await tester.pumpWidget(
      MaterialApp(
        home: WorkspacePage(
          initial: Workspace.empty(counterIdGen()),
          ids: counterIdGen(),
          documents: WorkspaceDocuments(services),
          onChanged: (_) {},
          display: display,
          onDisplayChanged: (_) async {},
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.byType(HomeAdSlot), findsNothing);
    expect(find.byKey(const Key('loaded-test-banner')), findsNothing);
    expect(fixture.adsGateway.consentRequests, 0);
  });
}
