import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/ads/ad_gateway.dart';
import 'package:pdf_no_app/ads/ads_controller.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/library_button.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/library/library_page.dart';
import 'package:pdf_no_app/library/library_store.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/purchase/purchase_controller.dart';
import 'package:pdf_no_app/purchase/purchase_gateway.dart';
import 'package:pdf_no_app/src/rust/api/editor_api.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdfrx/pdfrx.dart';

import 'acceptance_support.dart';

class _LocalSelection extends FileAccess {
  const _LocalSelection(this.file);

  final File file;

  @override
  Future<List<PickedDocument>> pickPdfs({bool multiple = true}) async => [
    PickedDocument(
      documentKey: file.uri.toString(),
      displayName: 'offline.pdf',
    ),
  ];
}

class _OfflineAds implements AdsGateway {
  int consentRequests = 0;
  int failedLoads = 0;

  @override
  Future<AdsConsentResult> requestConsent() async {
    consentRequests++;
    // Consent was granted earlier. The SDK can still attempt to load an ad.
    return const AdsConsentResult(
      canRequestAds: true,
      privacyOptionsRequired: false,
    );
  }

  @override
  Future<int?> getAnchoredAdaptiveBannerHeight(int width) async => 50;

  @override
  Future<LoadedAdBanner?> loadAdaptiveBanner(int width) async {
    failedLoads++;
    // The SDK adapter completes with null after onAdFailedToLoad.
    return null;
  }

  @override
  void cancelBannerRequests() {}

  @override
  Future<AdsConsentResult> showPrivacyOptions() => throw UnimplementedError();
}

class _OfflineStore implements PurchaseGateway {
  int productQueries = 0;
  int ownedQueries = 0;

  @override
  Stream<StorePurchaseUpdate> get purchaseUpdates => const Stream.empty();

  @override
  bool get restoreListsAllOwned => true;

  @override
  Future<StoreProductQuery> queryProducts(Set<String> productIds) async {
    productQueries++;
    return const StoreProductQuery(available: false);
  }

  @override
  Future<StoreRestoreResult> restorePurchases() async {
    // On Android, startup silently queries all owned purchases through this API.
    ownedQueries++;
    return const StoreRestoreResult.failure();
  }

  @override
  Future<bool> buy({required String productId, required bool consumable}) =>
      throw UnimplementedError();

  @override
  Future<void> completePurchase(StorePurchaseUpdate purchase) =>
      throw UnimplementedError();

  @override
  Future<void> consumePurchase(StorePurchaseUpdate purchase) =>
      throw UnimplementedError();

  @override
  Future<TipVerification> verifyTip(StorePurchaseUpdate purchase) async =>
      TipVerification.verified;

  @override
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() =>
      throw UnimplementedError();
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => bounded(initRust(), 'initialize Rust'));

  testWidgets('offline home, PDF editing and saved ad removal', (tester) async {
    final directory = await bounded(
      Directory.systemTemp.createTemp('offline-'),
      'create offline fixtures',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/offline.pdf');
    final editor = await bounded(
      EditorSession.createBlank(
        width: 300,
        height: 400,
        pageCount: 2,
        workspace: directory.path,
      ),
      'create synthetic PDF',
    );
    try {
      await bounded(editor.save(path: file.path), 'save synthetic PDF');
    } finally {
      editor.dispose();
    }

    final settingsFile = File('${directory.path}/settings.json');
    final library = LibraryStore(
      IoLibraryFileSystem(Directory('${directory.path}/library')),
    );
    final open = find.byKey(const Key('open-files')).hitTestable();

    Future<({PurchaseController purchases, _OfflineAds ads})> mountApp() async {
      final settings = JsonSettingsStore(settingsFile);
      final store = _OfflineStore();
      final purchases = PurchaseController(gateway: store, settings: settings);
      addTearDown(purchases.dispose);
      final adGateway = _OfflineAds();
      final ads = AdsController(purchases: purchases, gateway: adGateway);
      addTearDown(ads.dispose);
      final initialized = purchases.initialize();
      await tester.pumpWidget(
        PdfNoApp(
          locale: const Locale('ja'),
          services: AppServices(
            history: InMemoryHistoryRepository(),
            fileAccess: _LocalSelection(file),
            settings: settings,
            libraryStore: library,
            purchases: purchases,
            ads: ads,
          ),
        ),
      );
      await bounded(initialized, 'finish offline purchase queries');
      await waitFor(tester, open);
      expect(store.productQueries, 1);
      expect(store.ownedQueries, 1);
      expect(purchases.message, isNull);
      return (purchases: purchases, ads: adGateway);
    }

    void expectNoBlockingError() {
      expect(tester.takeException(), isNull);
      expect(find.byType(ErrorWidget), findsNothing);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect(
        find.text(
          lookupAppLocalizations(const Locale('ja')).purchaseStatusUnavailable,
        ),
        findsNothing,
      );
      expect(
        find.text(
          lookupAppLocalizations(const Locale('ja'))
              .purchaseStatusRestoreFailed,
        ),
        findsNothing,
      );
    }

    Future<void> waitForPdf(int pageCount) async {
      final viewer = find.byType(PdfViewer);
      expect(
        await pumpUntil(tester, 'display PDF with $pageCount pages', () {
          if (viewer.evaluate().length != 1) return false;
          final controller = tester.widget<PdfViewer>(viewer).controller;
          return controller != null &&
              controller.isReady &&
              controller.pageCount == pageCount &&
              controller.document.pages.first.isLoaded;
        }),
        isTrue,
      );
    }

    final first = await mountApp();
    expect(first.purchases.isAdRemovalPurchased, isFalse);
    expect(
      await pumpUntil(
        tester,
        'banner load fails offline',
        () => first.ads.failedLoads > 0,
      ),
      isTrue,
    );
    await settle(tester);
    expectNoBlockingError();

    final libraryButton = find.byType(HomeLibraryButton).hitTestable();
    await waitFor(tester, libraryButton);
    await tap(tester, libraryButton);
    await waitFor(tester, find.byType(LibraryPage));
    await waitFor(tester, find.text('このフォルダは空です'));
    await settle(tester);
    expectNoBlockingError();
    await tester.tap(find.byTooltip('戻る'));
    await waitFor(tester, open);
    await settle(tester);
    expectNoBlockingError();

    await tap(tester, open);
    await waitForPdf(2);
    await chooseMenuItem(tester, find.byTooltip('ワークスペースの表示と操作'), 'ページを整理');
    final secondPage = find.byKey(const ValueKey('organizer-page-1'));
    await waitFor(tester, secondPage.hitTestable());
    await tap(tester, secondPage.hitTestable());
    await waitFor(tester, find.text('2 ページ · 1 選択'));
    await tap(tester, find.byTooltip('削除').hitTestable());
    final delete = find.widgetWithText(FilledButton, '削除').hitTestable();
    await waitFor(tester, delete);
    await tap(tester, delete);
    await waitFor(tester, find.text('1 ページ · 0 選択'));

    await tap(tester, find.byTooltip('保存').hitTestable());
    await waitFor(tester, find.text('上書き保存'));
    await tap(tester, find.text('上書き保存'));
    final overwrite = find.widgetWithText(FilledButton, '上書き保存').hitTestable();
    await waitFor(tester, overwrite);
    await tap(tester, overwrite);
    await waitForPdf(1);
    await settle(tester);
    await tester.pumpWidget(const SizedBox.shrink());

    // Seed the on-disk entitlement before rebuilding the app and its services.
    final settings = JsonSettingsStore(settingsFile);
    await bounded(
      settings.savePurchaseSettings(PurchaseSettings(adRemovalPurchased: true)),
      'seed persisted ad removal',
    );
    final restarted = await mountApp();
    await settle(tester);
    expect(restarted.purchases.isAdRemovalPurchased, isTrue);
    expect((await settings.loadPurchaseSettings()).adRemovalPurchased, isTrue);
    expect(restarted.ads.consentRequests, 0);
    expect(restarted.ads.failedLoads, 0);
    expect(tester.getSize(find.byType(HomeAdSlot)).height, 0);
    expectNoBlockingError();

    await tap(tester, open);
    await waitForPdf(1);
    await tester.pumpWidget(const SizedBox.shrink());
    expect(tester.takeException(), isNull);
  }, timeout: const Timeout(Duration(minutes: 3)));
}
