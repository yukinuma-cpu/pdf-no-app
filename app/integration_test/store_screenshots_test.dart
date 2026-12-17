import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart' show RenderRepaintBoundary;
import 'package:flutter/services.dart' show SystemChrome, SystemUiMode;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf_no_app/ads/ad_gateway.dart';
import 'package:pdf_no_app/ads/ads_controller.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/conversion/image_pdf_page.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/library/library_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/purchase/purchase_controller.dart';
import 'package:pdf_no_app/purchase/purchase_gateway.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/workspace/workspace_store.dart';
import 'package:pdfrx/pdfrx.dart';

import 'acceptance_support.dart';

class _PurchasedStore implements PurchaseGateway {
  @override
  Stream<StorePurchaseUpdate> get purchaseUpdates => const Stream.empty();

  @override
  bool get restoreListsAllOwned => false;

  @override
  Future<StoreProductQuery> queryProducts(Set<String> ids) async =>
      const StoreProductQuery(available: true);

  @override
  Future<TipVerification> verifyTip(StorePurchaseUpdate purchase) async =>
      TipVerification.verified;

  @override
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() async =>
      AdRemovalEntitlement.owned;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnexpectedAds implements AdsGateway {
  int requests = 0;

  @override
  Future<AdsConsentResult> requestConsent() async {
    requests++;
    throw StateError('Purchased ad removal must bypass the ad gateway');
  }

  @override
  void cancelBannerRequests() {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<PickedImage> _drawPage(String title, Color accent, int page) async {
  const width = 840;
  const height = 1188;
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  void rectangle(double x, double y, double w, double h, Color color) {
    canvas.drawRect(Rect.fromLTWH(x, y, w, h), Paint()..color = color);
  }

  void text(String value, double x, double y, double size, Color color) {
    final painter = TextPainter(
      text: TextSpan(
        text: value,
        style: TextStyle(color: color, fontSize: size, height: 1.3),
      ),
      locale: _locale,
      textDirection: TextDirection.ltr,
    )..layout(maxWidth: width - x - 68);
    painter.paint(canvas, Offset(x, y));
    painter.dispose();
  }

  const paper = Color(0xfffaf8f1);
  const ink = Color(0xff162e38);
  rectangle(0, 0, 840, 1188, paper);
  rectangle(0, 0, 840, 325, ink);
  rectangle(68, 66, 56, 8, accent);
  text(_english ? 'Riverside Field Notes' : '水辺の観察ノート', 68, 100, 27, paper);
  text(title, 68, 153, 68, paper);
  const sections = _english
      ? [
          'Survey overview',
          'Sites and observations',
          'Next survey',
          'River habitats',
          'Plants along the bank',
          'Waterbird sightings',
          'Field sketches',
          'Survey summary',
        ]
      : [
          '調査の概要',
          '観察地点と記録',
          '次回の調査',
          '川の環境',
          '川岸の草花',
          '水鳥の観察',
          '野外スケッチ',
          '調査のまとめ',
        ];
  text(sections[page], 68, 254, 26, paper);
  text(
    _english
        ? 'We walked along the river to record seasonal changes in wildflowers and waterbirds.'
        : '川沿いを歩き、季節ごとの草花と\n水鳥の変化を記録しました。',
    68,
    384,
    32,
    ink,
  );
  text(_english ? 'Sightings by site' : '観察地点別の記録数', 68, 540, 29, ink);
  const sites = _english
      ? ['Upstream', 'Midstream', 'River mouth']
      : ['上流', '中流', '河口'];
  final barStart = _english ? 232.0 : 180.0;
  for (var site = 0; site < sites.length; site++) {
    final y = 623.0 + site * 77;
    final count = 8 + 4 * ((page + site) % 3);
    text(sites[site], 68, y - 4, 25, ink);
    rectangle(barStart, y, count * 27.0, 28, accent);
    text(
      _english ? '$count' : '$count 件',
      barStart + 16 + count * 27.0,
      y - 4,
      24,
      ink,
    );
  }
  rectangle(68, 1010, 704, 2, accent);
  text(
    _english ? 'Community Nature Group | Field Survey' : '市民観察会　フィールド資料',
    68,
    1050,
    25,
    ink,
  );
  text('0${page + 1}', 708, 1050, 25, ink);

  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(width, height);
    try {
      final png = (await image.toByteData(format: ui.ImageByteFormat.png))!;
      return PickedImage('page-$page.png', png.buffer.asUint8List());
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}

Future<void> _saveAnnotatedCopy(File source, File output) async {
  // A4: canvas coordinates above map to the PDF's bottom-left point space.
  const followUp = _english
      ? 'Survey the river mouth next time'
      : '次回は河口の観察地点を追加';
  const annotations = [
    AnnotationDto(
      id: '',
      page: 0,
      rect: RectDto(x1: 527, y1: 514, x2: 550, y2: 537),
      opacity: 1,
      contents: _english ? 'Add a photo of the survey site' : '観察地点の写真を追加',
      subtype: AnnotationSubtype.text,
      quadPoints: [],
      strokes: [],
      borderWidth: 0,
      fontSize: 0,
      icon: 'Note',
    ),
    AnnotationDto(
      id: '',
      page: 0,
      rect: RectDto(x1: 47, y1: 531, x2: 412, y2: 554),
      color: ColorDto(r: 1, g: 0.83, b: 0.25),
      opacity: 0.45,
      contents: _english ? 'Survey overview' : '観察の概要',
      subtype: AnnotationSubtype.highlight,
      quadPoints: [
        QuadDto(
          points: [
            PointDto(x: 47, y: 554),
            PointDto(x: 412, y: 554),
            PointDto(x: 47, y: 531),
            PointDto(x: 412, y: 531),
          ],
        ),
      ],
      strokes: [],
      borderWidth: 0,
      fontSize: 0,
    ),
    AnnotationDto(
      id: '',
      page: 0,
      rect: RectDto(x1: 47, y1: 156, x2: 510, y2: 185),
      opacity: 1,
      contents: followUp,
      subtype: AnnotationSubtype.freeText,
      quadPoints: [],
      strokes: [],
      borderWidth: 0,
      text: followUp,
      fontSize: 19,
      textColor: ColorDto(r: 0.1, g: 0.25, b: 0.6),
    ),
    AnnotationDto(
      id: '',
      page: 0,
      rect: RectDto(x1: 174, y1: 352, x2: 304, y2: 370),
      opacity: 1,
      contents: _english ? 'Handwritten underline' : '手書きの下線',
      subtype: AnnotationSubtype.ink,
      color: ColorDto(r: 0.84, g: 0.19, b: 0.22),
      quadPoints: [],
      strokes: [
        [
          PointDto(x: 178, y: 365),
          PointDto(x: 211, y: 358),
          PointDto(x: 246, y: 356),
          PointDto(x: 300, y: 363),
        ],
      ],
      borderWidth: 4,
      fontSize: 0,
    ),
  ];
  final session = await AnnotationSession.open(path: source.path);
  try {
    for (final annotation in annotations) {
      await session.add(annotation: annotation);
    }
    await session.save(path: output.path);
  } finally {
    session.dispose();
  }
}

const _screenshotLanguage = String.fromEnvironment(
  'SCREENSHOT_LOCALE',
  defaultValue: 'ja',
);

const _locale = Locale(_screenshotLanguage);
const _english = _screenshotLanguage == 'en';
const _organizerPageCount = 8;
final _screenshotStrings = lookupAppLocalizations(_locale);

Future<void> _seedHistory(InMemoryHistoryRepository history) async {
  const entries = [
    (3, 9, '自治会だより_6月号.pdf', 'Community Newsletter June.pdf', false),
    (8, 14, '取扱説明書_プリンター.pdf', 'Printer Manual.pdf', true),
    (11, 11, '旅行のしおり.pdf', 'Trip Itinerary.pdf', false),
    (12, 15, '研究ノート_第3章.pdf', 'Research Notes Ch3.pdf', false),
    (15, 7, '見積書_2026-06.pdf', 'Quote 2026-06.pdf', false),
    (15, 8, '6月定例会議資料.pdf', 'June Team Meeting.pdf', true),
    (15, 9, '河川敷の案内図.pdf', 'Riverside Trail Map.pdf', false),
  ];
  for (final (day, hour, japanese, english, favorite) in entries) {
    final openedAt = DateTime(2026, 6, day, hour);
    final docKey = 'fixture:history-$day-$hour';
    final nowMs = openedAt.millisecondsSinceEpoch;
    final openId = await history.recordOpen(
      docKey: docKey,
      displayName: _english ? english : japanese,
      nowMs: nowMs,
      utcOffsetMin: openedAt.timeZoneOffset.inMinutes,
    );
    await history.recordClose(
      openId: openId!,
      nowMs: nowMs,
      lastPage: 1,
      lastZoom: 1,
    );
    if (favorite) {
      await history.setFavorite(docKey: docKey, favorite: true);
    }
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initRust);

  testWidgets('capture six store listing screens', (tester) async {
    final showDebugBanner = WidgetsApp.debugAllowBannerOverride;
    WidgetsApp.debugAllowBannerOverride = false;
    addTearDown(() => WidgetsApp.debugAllowBannerOverride = showDebugBanner);
    if (Platform.isAndroid) {
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    final cache = await getTemporaryDirectory();
    final directory = await cache.createTemp('store-fixtures-');
    addTearDown(() => directory.delete(recursive: true));
    final access = FakeFileAccess();
    final history = InMemoryHistoryRepository();
    await _seedHistory(history);
    final now = DateTime(2026, 6, 15, 10);
    final selection = <PickedDocument>[];
    for (final (title, accent, pageCount) in const [
      (
        _english ? 'Spring Field Notes' : '春の観察記録',
        Color(0xff5bb59c),
        _organizerPageCount,
      ),
      (_english ? 'Summer Survey Plan' : '夏の観察計画', Color(0xffefa95c), 3),
    ]) {
      final images = [
        for (var page = 0; page < pageCount; page++)
          await _drawPage(title, accent, page),
      ];
      final bytes = (await encodeImagePdf(
        images,
        Uint8List(images.length),
        const ImagePdfOptions('a4', 'portrait', 0, 'contain'),
        () => false,
        (_) {},
      ))!;
      final source = await File('${directory.path}/$title.pdf')
          .writeAsBytes(bytes);
      final annotationSuffix = _english ? 'annotated' : '注釈';
      final file = File('${directory.path}/$title-$annotationSuffix.pdf');
      await _saveAnnotatedCopy(source, file);
      access.files[file.path] = await file.readAsBytes();
      selection.add(
        PickedDocument(
          documentKey: file.uri.toString(),
          displayName: '$title.pdf',
        ),
      );
    }

    final settings = InMemorySettingsStore();
    await settings.savePurchaseSettings(
      PurchaseSettings(adRemovalPurchased: true),
    );
    final purchases = PurchaseController(
      gateway: _PurchasedStore(),
      settings: settings,
    );
    addTearDown(purchases.dispose);
    await purchases.initialize();
    final adGateway = _UnexpectedAds();
    final ads = AdsController(purchases: purchases, gateway: adGateway);
    addTearDown(ads.dispose);
    final store = JsonWorkspaceStore(File('${directory.path}/workspace.json'));
    final screenshotBoundary = GlobalKey();
    Widget app({JsonWorkspaceStore? workspaceStore}) => RepaintBoundary(
      key: screenshotBoundary,
      child: PdfNoApp(
        locale: _locale,
        services: AppServices(
          history: history,
          fileAccess: access,
          settings: settings,
          libraryStore: LibraryStore(
            IoLibraryFileSystem(Directory('${directory.path}/library')),
          ),
          purchases: purchases,
          ads: ads,
          clock: () => now,
          workspaceStore: workspaceStore,
        ),
      ),
    );

    final viewers = find.byType(PdfViewer);
    List<PdfViewerController> controllers() => [
      for (final viewer in tester.widgetList<PdfViewer>(viewers))
        if (viewer.controller case final controller? when controller.isReady)
          controller,
    ];
    Future<void> waitForViewers(int count) async {
      expect(
        await pumpUntil(tester, '$count rendered PDF viewers', () {
          final ready = controllers();
          return viewers.evaluate().length == count &&
              ready.length == count &&
              ready.every(
                (controller) => controller.document.pages.first.isLoaded,
              );
        }),
        isTrue,
      );
    }

    Future<void> unmount() async {
      await tester.pumpWidget(const SizedBox.shrink());
      expect(
        await pumpUntil(
          tester,
          'release PDF handles',
          () => access.openHandles.isEmpty,
        ),
        isTrue,
      );
    }

    final open = find.byKey(const Key('open-files')).hitTestable();
    Future<void> openPdfs(List<PickedDocument> documents) async {
      access.nextSelection = documents;
      expect(
        await pumpUntil(tester, 'file picker enabled', () {
          return open.evaluate().isNotEmpty &&
              tester.widget<FilledButton>(open).onPressed != null;
        }),
        isTrue,
      );
      await tap(tester, open);
      await waitForViewers(1);
    }

    await tester.pumpWidget(app(workspaceStore: store));
    await openPdfs(selection);
    expect(
      await pumpUntil(tester, 'save two tabs', () async {
        return (await store.load())?.workspace.allViews.length ==
            selection.length;
      }),
      isTrue,
    );
    await history.setFavorite(
      docKey: selection.first.documentKey,
      favorite: true,
    );
    await unmount();
    await tester.pumpWidget(app(workspaceStore: store));
    final resume = find.text(_screenshotStrings.resumeTabs(2)).hitTestable();
    await waitFor(tester, resume);
    await waitFor(tester, find.text(selection.first.displayName));
    expect(purchases.isAdRemovalPurchased, isTrue);
    expect(tester.getSize(find.byType(HomeAdSlot)).height, 0);
    final screenshotsFolder = await Directory(
      '${cache.path}/m1-screenshots/$_screenshotLanguage',
    ).create(recursive: true);
    Future<void> capture(String name) async {
      await settle(tester);
      final thumbnails = find.byType(PdfPageView);
      final thumbnailImages = find.descendant(
        of: thumbnails,
        matching: find.byWidgetPredicate(
          (widget) => widget is RawImage && widget.image != null,
        ),
      );
      var renderStates = <PdfVisibleRenderState>[];
      var renderedThumbnails = 0;
      var thumbnailCount = 0;
      const renderTimeout = Duration(seconds: 30);
      final ready = await pumpUntil(tester, '$name PDF images', () {
        renderStates = [
          for (final viewer in tester.widgetList<PdfViewer>(viewers))
            viewer.controller?.visibleRenderState.value ??
                PdfVisibleRenderState.detached,
        ];
        thumbnailCount = thumbnails.evaluate().length;
        renderedThumbnails = thumbnailImages.evaluate().length;
        return renderStates.every(
              (state) =>
                  state == PdfVisibleRenderState.ready ||
                  state == PdfVisibleRenderState.noVisiblePages ||
                  state == PdfVisibleRenderState.hidden,
            ) &&
            renderedThumbnails == thumbnailCount &&
            !tester.binding.hasScheduledFrame;
      }, timeout: renderTimeout);
      expect(
        ready,
        isTrue,
        reason:
            '$name PDF images did not settle within $renderTimeout. '
            'Viewers: $renderStates. '
            'Thumbnails: $renderedThumbnails/$thumbnailCount.',
      );
      expect(tester.takeException(), isNull);
      const width = int.fromEnvironment('STORE_SCREENSHOT_WIDTH');
      const height = int.fromEnvironment('STORE_SCREENSHOT_HEIGHT');
      // Capture the Flutter scene without the native window's system bars.
      final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(screenshotBoundary),
      );
      final background = Theme.of(tester.element(find.byType(Scaffold).first))
          .scaffoldBackgroundColor;
      final scene = await boundary.toImage(
        pixelRatio: tester.view.devicePixelRatio,
      );
      try {
        final outputWidth = width > 0 ? width : scene.width;
        final outputHeight = height > 0 ? height : scene.height;
        final recorder = ui.PictureRecorder();
        final canvas = Canvas(recorder);
        // Match the active theme wherever the Flutter scene is transparent.
        canvas.drawColor(background, ui.BlendMode.src);
        canvas.drawImageRect(
          scene,
          Rect.fromLTWH(0, 0, scene.width.toDouble(), scene.height.toDouble()),
          Rect.fromLTWH(0, 0, outputWidth.toDouble(), outputHeight.toDouble()),
          Paint()..filterQuality = ui.FilterQuality.high,
        );
        final picture = recorder.endRecording();
        try {
          final image = await picture.toImage(outputWidth, outputHeight);
          try {
            final png = (await image.toByteData(
              format: ui.ImageByteFormat.png,
            ))!;
            await File('${screenshotsFolder.path}/$name.png')
                .writeAsBytes(png.buffer.asUint8List());
          } finally {
            image.dispose();
          }
        } finally {
          picture.dispose();
        }
      } finally {
        scene.dispose();
      }
    }

    await capture('01-home');
    await tap(tester, resume);
    await waitForViewers(1);
    expect(find.byTooltip(_screenshotStrings.openTabs(2)), findsOneWidget);
    Future<void> workspaceAction(String label) async {
      await chooseMenuItem(
        tester,
        find.byTooltip(_screenshotStrings.workspaceActions),
        label,
      );
      await settle(tester);
    }

    Future<void> showPage(PdfViewerController controller, int page) async {
      await controller.goToPage(pageNumber: page, duration: Duration.zero);
      expect(
        await pumpUntil(
          tester,
          'show page $page',
          () => controller.pageNumber == page,
        ),
        isTrue,
      );
    }

    await workspaceAction(_screenshotStrings.splitSideBySide);
    await waitForViewers(2);
    expect(
      tester.getRect(viewers.at(0)).right,
      lessThan(tester.getRect(viewers.at(1)).left),
    );
    await showPage(controllers().last, 3);
    await capture('02-split');

    await workspaceAction(_screenshotStrings.openFloatingWindow);
    await waitForViewers(3);
    await workspaceAction(_screenshotStrings.openFloatingWindow);
    await waitForViewers(4);
    await showPage(controllers().last, 2);
    await capture('03-floating');

    await tester.binding.handlePopRoute();
    await waitFor(
      tester,
      find.byTooltip(_screenshotStrings.history).hitTestable(),
    );
    await tap(tester, find.byTooltip(_screenshotStrings.history).hitTestable());
    await waitFor(tester, find.text(_screenshotStrings.calendar).hitTestable());
    await tap(tester, find.text(_screenshotStrings.calendar).hitTestable());
    final day = find.byKey(const ValueKey('calendar-day-15'));
    await waitFor(
      tester,
      find.descendant(of: day, matching: find.byType(Badge)),
    );
    // The day can sit below the fold on short screens; scroll it into view.
    await tester.ensureVisible(day);
    await tester.pumpAndSettle();
    await tap(tester, day.hitTestable());
    final calendar = find.byKey(const PageStorageKey('history-calendar'));
    final monthHeader = find.descendant(
      of: calendar,
      matching: find.byTooltip(_screenshotStrings.previousMonth),
    );
    // Align the calendar header after selecting the day, with its rows below.
    await tester.ensureVisible(monthHeader);
    await waitFor(tester, monthHeader.hitTestable());
    expect(day.hitTestable(), findsOneWidget);
    await waitFor(
      tester,
      find
          .descendant(
            of: calendar,
            matching: find.byTooltip(_screenshotStrings.removeFavorite),
          )
          .hitTestable()
          .first,
    );
    await capture('04-history');

    await unmount();
    await tester.pumpWidget(app());
    await openPdfs([selection.first]);
    await chooseMenuItem(
      tester,
      find.byTooltip(_screenshotStrings.workspaceActions),
      _screenshotStrings.organizePages,
    );
    for (final index in [0, 1]) {
      final page = find.byKey(ValueKey('organizer-page-$index')).hitTestable();
      await waitFor(tester, page);
      await tap(tester, page);
    }
    await waitFor(
      tester,
      find.text(_screenshotStrings.organizerSelection(_organizerPageCount, 2)),
    );
    await capture('05-organizer');

    await unmount();
    await settings.saveDisplaySettings(
      const DisplaySettings(
        theme: AppTheme.dark,
        pageLayout: PageLayoutMode.spread,
      ),
    );
    await tester.pumpWidget(app());
    await openPdfs([selection.first]);
    expect(Theme.of(tester.element(viewers)).brightness, Brightness.dark);
    final pages = controllers().single.layout.pageLayouts;
    expect(pages[0].top, pages[1].top);
    expect(pages[0].left, lessThan(pages[1].left));
    await capture('06-annotations');
    expect(adGateway.requests, 0);
    await unmount();
  }, timeout: const Timeout(Duration(minutes: 5)));
}
