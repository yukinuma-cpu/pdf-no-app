import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_mobile_ads/google_mobile_ads.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/ads/ad_configuration.dart';
import 'package:pdf_no_app/ads/ad_gateway.dart';
import 'package:pdf_no_app/ads/ads_controller.dart';
import 'package:pdf_no_app/ads/google_mobile_ads_gateway.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/history/history_repository.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/purchase/purchase_controller.dart';
import 'package:pdf_no_app/purchase/purchase_gateway.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/ui/workspace_view.dart';
import 'package:pdf_no_app/workspace/workspace.dart';

class _DelayedTimeline extends InMemoryHistoryRepository {
  final ready = Completer<void>();

  @override
  Future<List<HistoryEntry>> timeline({required int limit}) async {
    await ready.future;
    return super.timeline(limit: limit);
  }
}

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

  var entitlement = AdRemovalEntitlement.unknown;

  @override
  Future<TipVerification> verifyTip(StorePurchaseUpdate purchase) async =>
      TipVerification.verified;

  @override
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() async => entitlement;

  void completeAdRemoval() {
    entitlement = AdRemovalEntitlement.owned;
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
  int loadCalls = 0;
  int heightCalls = 0;
  int cancelCalls = 0;
  Completer<LoadedAdBanner?>? pendingLoad;
  Future<void>? pendingConsent;
  Future<AdRequest?> Function()? configureBannerRequest;
  final configuredRequests = <AdRequest>[];
  final widths = <int>[];
  final heightWidths = <int>[];
  final banners = <_TestBanner>[];

  int _heightForWidth(int width) => width > 800 ? 90 : 50;

  @override
  Future<AdsConsentResult> requestConsent() async {
    consentRequests++;
    await pendingConsent;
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
    if (configureBannerRequest case final configure?) {
      final request = await configure();
      if (request == null) return null;
      configuredRequests.add(request);
    }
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

class _DelayedPurchaseSettings extends InMemorySettingsStore {
  final loaded = Completer<PurchaseSettings>();

  @override
  Future<PurchaseSettings> loadPurchaseSettings() => loaded.future;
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

Widget _home(
  _Fixture fixture,
  ValueNotifier<DisplaySettings> display, {
  InMemoryHistoryRepository? history,
}) => MaterialApp(
  locale: const Locale('ja'),
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  home: HomePage(
    services: AppServices(
      history: history ?? InMemoryHistoryRepository(),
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
  test(
    'banner configuration selects each platform and defaults to test IDs',
    () {
      expect(
        AdsConfiguration.bannerIdFor(
          TargetPlatform.android,
          android: '',
          ios: '',
        ),
        AdsConfiguration.androidTestBannerId,
      );
      expect(
        AdsConfiguration.bannerIdFor(TargetPlatform.iOS, android: '', ios: ''),
        AdsConfiguration.iosTestBannerId,
      );
      for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
        expect(
          AdsConfiguration.bannerIdFor(
            platform,
            android: '',
            ios: '',
            allowTestIds: false,
          ),
          isEmpty,
          reason: 'release builds must not fall back to sample ad units',
        );
      }
      expect(
        AdsConfiguration.bannerIdFor(
          TargetPlatform.android,
          android: 'android',
          ios: 'ios',
        ),
        'android',
      );
      expect(
        AdsConfiguration.bannerIdFor(
          TargetPlatform.iOS,
          android: 'android',
          ios: 'ios',
        ),
        'ios',
      );
    },
  );

  TestWidgetsFlutterBinding.ensureInitialized();
  const tracking = MethodChannel('pdfnoapp/tracking');
  const mobileAds = MethodChannel('plugins.flutter.io/google_mobile_ads');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  test(
    'saved ad removal blocks all advertising channels during startup',
    () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      final calls = <String>[];
      for (final channel in [
        tracking,
        mobileAds,
        const MethodChannel('plugins.flutter.io/google_mobile_ads/ump'),
      ]) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          throw MissingPluginException(call.method);
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      }
      final settings = _DelayedPurchaseSettings();
      final store = _PurchaseGateway();
      final purchases = PurchaseController(gateway: store, settings: settings);
      final ads = AdsController(
        purchases: purchases,
        gateway: GoogleMobileAdsGateway(),
      );
      addTearDown(() async {
        ads.dispose();
        purchases.dispose();
        await store.close();
      });
      final starting = purchases.initialize();
      final preparing = ads.prepare();
      await Future<void>.delayed(Duration.zero);
      expect(calls, isEmpty);
      settings.loaded.complete(PurchaseSettings(adRemovalPurchased: true));
      await starting;
      expect(await preparing, isFalse);
      expect(await ads.loadAdaptiveBanner(320), isNull);
      expect(calls, isEmpty);
    },
  );

  Future<void> untilRequests(
    WidgetTester tester,
    _Fixture fixture,
    int count,
  ) async {
    for (var i = 0; i < 20; i++) {
      if (fixture.adsGateway.configuredRequests.length >= count) return;
      await tester.idle();
      await tester.pump();
    }
  }

  void fakeChannels({
    required String Function() status,
    required String Function() request,
    required List<bool> sameAppKey,
  }) {
    messenger.setMockMethodCallHandler(tracking, (call) async {
      return switch (call.method) {
        'status' => status(),
        'request' => request(),
        _ => throw MissingPluginException(call.method),
      };
    });
    messenger.setMockMethodCallHandler(mobileAds, (call) async {
      // MobileAds.instance sends `_init` once, on whichever test touches it
      // first.
      if (call.method == '_init') return null;
      // No expect() here: it conflicts with guarded tester calls such as
      // idle() that are running while the channel replies.
      if (call.method != 'MobileAds#setSameAppKeyEnabled') {
        throw MissingPluginException(call.method);
      }
      sameAppKey.add(call.arguments['isEnabled'] as bool);
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(tracking, null);
      messenger.setMockMethodCallHandler(mobileAds, null);
    });
  }

  for (final initial in [
    'authorized',
    'denied',
    'restricted',
    'notDetermined',
  ]) {
    test('ATT $initial configures banner fields and requests at most once', () async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      var status = initial;
      var requests = 0;
      final sameAppKey = <bool>[];
      fakeChannels(
        status: () => status,
        request: () {
          requests++;
          status = 'alreadyRequested';
          return 'notDetermined';
        },
        sameAppKey: sameAppKey,
      );
      final authorized = initial == 'authorized';
      // A new gateway simulates reopening the app with the saved request flag.
      for (var i = 0; i < 2; i++) {
        final adRequest = (await GoogleMobileAdsGateway()
            .configureBannerRequest())!;
        expect(adRequest.nonPersonalizedAds, authorized ? isNull : isTrue);
        expect(adRequest.keywords, isNull);
        expect(adRequest.contentUrl, isNull);
        expect(adRequest.neighboringContentUrls, isNull);
        expect(adRequest.extras, isNull);
      }
      expect(sameAppKey, [authorized, authorized]);
      expect(requests, initial == 'notDetermined' ? 1 : 0);
    });
  }

  test('Android keeps NPA without using ATT or Same App Key', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final sameAppKey = <bool>[];
    fakeChannels(
      status: () => throw StateError('unexpected ATT status check'),
      request: () => throw StateError('unexpected ATT request'),
      sameAppKey: sameAppKey,
    );
    final request = await GoogleMobileAdsGateway().configureBannerRequest();
    expect(request?.nonPersonalizedAds, isTrue);
    expect(sameAppKey, isEmpty);
  });

  testWidgets(
    'home waits for UMP and an active app, then loads after ATT denial',
    (tester) async {
      final fixture = await _fixture();
      addTearDown(fixture.dispose);
      final display = ValueNotifier(const DisplaySettings());
      addTearDown(display.dispose);
      final pendingConsent = Completer<void>();
      final sameAppKey = <bool>[];
      var active = false;
      var trackingStatus = 'notDetermined';
      var statusChecks = 0;
      var requests = 0;
      fakeChannels(
        status: () {
          statusChecks++;
          return active ? trackingStatus : 'inactive';
        },
        request: () {
          requests++;
          return trackingStatus = 'denied';
        },
        sameAppKey: sameAppKey,
      );
      final gateway = GoogleMobileAdsGateway();
      fixture.adsGateway
        ..pendingConsent = pendingConsent.future
        ..configureBannerRequest = gateway.configureBannerRequest;
      await tester.pumpWidget(_home(fixture, display));
      await tester.pumpAndSettle();
      expect(fixture.adsGateway.consentRequests, 1);
      expect(statusChecks, 0);

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      pendingConsent.complete();
      await tester.pumpAndSettle();
      expect(statusChecks, 1);
      expect(requests, 0);
      expect(fixture.adsGateway.configuredRequests, isEmpty);
      expect(find.byKey(const Key('loaded-test-banner')), findsNothing);

      active = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      // Resume runs three channel round trips (status, request,
      // setSameAppKeyEnabled) before the banner request exists.
      await untilRequests(tester, fixture, 1);
      expect(
        fixture.adsGateway.configuredRequests.single.nonPersonalizedAds,
        isTrue,
      );
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);

      active = false;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      active = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await untilRequests(tester, fixture, 2);
      await tester.pumpAndSettle();
      expect(requests, 1);
      expect(fixture.adsGateway.configuredRequests, hasLength(2));
      expect(
        fixture.adsGateway.configuredRequests.map(
          (ad) => ad.nonPersonalizedAds,
        ),
        everyElement(isTrue),
      );
      // Same App Key is never enabled while ATT is not authorized.
      expect(sameAppKey, isNotEmpty);
      expect(sameAppKey, everyElement(isFalse));
      expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);
      final open = tester.widget<FilledButton>(
        find.byKey(const Key('open-files')),
      );
      expect(open.onPressed, isNotNull);
    },
    variant: const TargetPlatformVariant({TargetPlatform.iOS}),
  );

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
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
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

  testWidgets(
    'shell shares a banner and reserves its height on empty favorites',
    (tester) async {
      final fixture = await _fixture();
      addTearDown(fixture.dispose);
      final display = ValueNotifier(const DisplaySettings());
      addTearDown(display.dispose);
      final history = InMemoryHistoryRepository();
      await history.recordOpen(
        docKey: 'doc',
        displayName: 'Document.pdf',
        nowMs: 0,
        utcOffsetMin: 0,
      );
      await tester.pumpWidget(_home(fixture, display, history: history));
      await tester.pumpAndSettle();
      final first = fixture.adsGateway.banners.single;
      final height = tester.getSize(find.byType(HomeAdSlot)).height;
      for (final label in ['タイムライン', 'カレンダー', 'ホーム']) {
        await tester.tap(find.widgetWithText(NavigationDestination, label));
        await tester.pumpAndSettle();
        expect(fixture.adsGateway.loadCalls, 1);
        expect(first.disposed, isFalse);
        expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);
      }
      await tester.tap(find.widgetWithText(NavigationDestination, 'お気に入り'));
      await tester.pumpAndSettle();
      expect(first.disposed, isTrue);
      expect(find.byKey(const Key('loaded-test-banner')), findsNothing);
      expect(tester.getSize(find.byType(HomeAdSlot)).height, height);
      expect(fixture.adsGateway.loadCalls, 1);
    },
  );

  testWidgets('empty timeline and calendar do not request ads', (tester) async {
    final fixture = await _fixture();
    addTearDown(fixture.dispose);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);
    await tester.pumpWidget(_home(fixture, display));
    await tester.pumpAndSettle();
    for (final label in ['タイムライン', 'カレンダー']) {
      await tester.tap(find.widgetWithText(NavigationDestination, label));
      await tester.pumpAndSettle();
      expect(fixture.adsGateway.loadCalls, 1);
      expect(find.byKey(const Key('loaded-test-banner')), findsNothing);
    }
  });

  testWidgets(
    'loading timeline waits and an unfinished swipe keeps its banner',
    (tester) async {
      final fixture = await _fixture();
      addTearDown(fixture.dispose);
      final display = ValueNotifier(const DisplaySettings());
      addTearDown(display.dispose);
      final history = _DelayedTimeline();
      await history.recordOpen(
        docKey: 'doc',
        displayName: 'Document.pdf',
        nowMs: 0,
        utcOffsetMin: 0,
      );
      await tester.pumpWidget(_home(fixture, display, history: history));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(NavigationDestination, 'お気に入り'));
      await tester.pumpAndSettle();
      final loads = fixture.adsGateway.loadCalls;
      await tester.tap(find.widgetWithText(NavigationDestination, 'タイムライン'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('loaded-test-banner')), findsNothing);
      expect(fixture.adsGateway.loadCalls, loads);
      history.ready.complete();
      await tester.pumpAndSettle();
      final banner = fixture.adsGateway.banners.last;
      final bounds = tester.getRect(find.byType(PageView));
      final drag = await tester.startGesture(
        bounds.centerLeft + const Offset(24, 0),
      );
      final offset = Offset(bounds.width * 0.7, 0);
      await drag.moveBy(offset);
      await tester.pump();
      expect(banner.disposed, isFalse);
      await drag.moveBy(-offset);
      await drag.up();
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);
      expect(banner.disposed, isFalse);
      expect(fixture.adsGateway.loadCalls, loads + 1);
    },
  );

  testWidgets('home banner is released while another screen covers home', (
    tester,
  ) async {
    final fixture = await _fixture();
    addTearDown(fixture.dispose);
    final display = ValueNotifier(const DisplaySettings());
    addTearDown(display.dispose);

    await tester.pumpWidget(_home(fixture, display));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);
    final first = fixture.adsGateway.banners.single;

    final navigator = tester.state<NavigatorState>(find.byType(Navigator));
    unawaited(
      navigator.push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    // A covered banner would keep refreshing and reporting impressions.
    expect(first.disposed, isTrue);
    final loadsWhileCovered = fixture.adsGateway.loadCalls;
    await tester.pump(const Duration(minutes: 2));
    expect(fixture.adsGateway.loadCalls, loadsWhileCovered);

    navigator.pop();
    await tester.pumpAndSettle();
    expect(fixture.adsGateway.loadCalls, loadsWhileCovered + 1);
    expect(find.byKey(const Key('loaded-test-banner')), findsOneWidget);
    expect(fixture.adsGateway.banners.last.disposed, isFalse);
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
        locale: const Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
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
