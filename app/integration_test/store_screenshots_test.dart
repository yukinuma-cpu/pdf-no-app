import 'dart:io';
import 'dart:math' as math;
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
import 'package:pdf_no_app/workspace/workspace.dart' as ws;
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
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() async =>
      AdRemovalEntitlement.owned;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _UnpurchasedStore extends _PurchasedStore {
  // Real store prices (App Store JPN / USA), so the review screenshot matches.
  static final offers = {
    PurchaseProductIds.removeAds: (
      _screenshotStrings.removeAds,
      _english ? r'$0.49' : '¥100',
    ),
    PurchaseProductIds.supportSmall: (
      _screenshotStrings.smallTip,
      _english ? r'$0.49' : '¥100',
    ),
    PurchaseProductIds.supportMedium: (
      _screenshotStrings.mediumTip,
      _english ? r'$1.99' : '¥300',
    ),
    PurchaseProductIds.supportLarge: (
      _screenshotStrings.largeTip,
      _english ? r'$5.99' : '¥1,000',
    ),
  };

  @override
  Future<StoreProductQuery> queryProducts(Set<String> ids) async =>
      StoreProductQuery(
        available: true,
        products: {
          for (final MapEntry(key: id, value: (title, price)) in offers.entries)
            if (ids.contains(id))
              id: StoreProduct(id: id, title: title, price: price),
        },
      );

  @override
  Future<AdRemovalEntitlement> checkAdRemovalEntitlement() async =>
      AdRemovalEntitlement.notFound;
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

Future<PickedImage> _drawPage(
  String title,
  Color accent,
  int page, {
  required bool plan,
}) async {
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
  rectangle(0, 0, 840, 325, plan ? const Color(0xfff3dfb9) : ink);
  final headingColor = plan ? ink : paper;
  rectangle(68, 66, 56, 8, accent);
  text(
    _english ? 'Riverside Field Notes' : '水辺の観察ノート',
    68,
    100,
    27,
    headingColor,
  );
  text(title, 68, 153, 68, headingColor);
  if (plan) {
    const stops = _english
        ? ['North bridge', 'Bird hide', 'River mouth']
        : ['北の橋', '野鳥観察小屋', '河口'];
    if (page == 1) {
      text(_english ? 'Route map' : '観察ルート', 68, 254, 26, ink);
      rectangle(68, 384, 704, 558, const Color(0xffe7ebd9));
      final river = Path()
        ..moveTo(490, 384)
        ..cubicTo(412, 538, 235, 539, 282, 664)
        ..cubicTo(330, 773, 570, 786, 530, 942);
      canvas.drawPath(
        river,
        Paint()
          ..color = const Color(0xff7db8c5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 64,
      );
      const markers = [Offset(480, 455), Offset(327, 665), Offset(556, 864)];
      for (var i = 0; i < stops.length; i++) {
        final marker = markers[i];
        canvas.drawCircle(marker, 13, Paint()..color = ink);
        text(stops[i], marker.dx + 25, marker.dy - 18, 28, ink);
      }
    } else {
      text(_english ? 'Survey schedule' : '調査日程', 68, 254, 26, ink);
      rectangle(68, 384, 704, 76, accent);
      text(_english ? 'Time' : '時刻', 94, 402, 30, ink);
      text(_english ? 'Survey stop' : '観察地点', 300, 402, 30, ink);
      for (var i = 0; i < stops.length; i++) {
        final y = 460.0 + 120 * i;
        rectangle(68, y, 704, 119, const Color(0xfff5ecdb));
        text('0${7 + i}:30', 94, y + 36, 32, ink);
        text(stops[i], 300, y + 36, 32, ink);
      }
    }
  } else {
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
    text(sections[page], 68, 254, 26, headingColor);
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

Future<void> _saveAnnotatedCopy(
  File source,
  File output, {
  bool closeUp = false,
}) async {
  // A4: canvas coordinates above map to the PDF's bottom-left point space.
  final followUp = closeUp
      ? (_english ? 'Next stop: river mouth' : '次回は河口へ')
      : (_english ? 'Survey the river mouth next time' : '次回は河口の観察地点を追加');
  final annotations = [
    AnnotationDto(
      id: '',
      page: 0,
      rect: closeUp
          ? const RectDto(x1: 475, y1: 502, x2: 507, y2: 534)
          : const RectDto(x1: 527, y1: 514, x2: 550, y2: 537),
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
      opacity: closeUp ? 0.6 : 0.45,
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
      rect: closeUp
          ? const RectDto(x1: 47, y1: 210, x2: 485, y2: 260)
          : const RectDto(x1: 47, y1: 156, x2: 510, y2: 185),
      opacity: 1,
      contents: followUp,
      subtype: AnnotationSubtype.freeText,
      quadPoints: [],
      strokes: [],
      borderWidth: 0,
      text: followUp,
      fontSize: closeUp ? 32 : 19,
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
      borderWidth: closeUp ? 8 : 4,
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
    late final PickedDocument annotationCloseUp;
    for (final (title, name, accent, pageCount, plan) in const [
      (
        _english ? 'Spring Field Notes' : '春の観察記録',
        _english ? 'Notes.pdf' : '観察.pdf',
        Color(0xff5bb59c),
        _organizerPageCount,
        false,
      ),
      (
        _english ? 'Summer Survey Plan' : '夏の観察計画',
        _english ? 'Plan.pdf' : '計画.pdf',
        Color(0xffefa95c),
        3,
        true,
      ),
    ]) {
      final images = [
        for (var page = 0; page < pageCount; page++)
          await _drawPage(title, accent, page, plan: plan),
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
      final file = plan ? source : File('${directory.path}/annotated-$name');
      if (!plan) {
        await _saveAnnotatedCopy(source, file);
        final closeUp = File('${directory.path}/close-up-$name');
        await _saveAnnotatedCopy(source, closeUp, closeUp: true);
        access.files[closeUp.path] = await closeUp.readAsBytes();
        annotationCloseUp = PickedDocument(
          documentKey: closeUp.uri.toString(),
          displayName: name,
        );
      }
      access.files[file.path] = await file.readAsBytes();
      selection.add(
        PickedDocument(documentKey: file.uri.toString(), displayName: name),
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
    expect(find.byType(InputChip), findsNWidgets(2));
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

    await chooseMenuItem(
      tester,
      find.byTooltip(_screenshotStrings.workspaceActions),
      _screenshotStrings.splitSideBySide,
    );
    await waitForViewers(2);
    expect(
      tester.getRect(viewers.at(0)).right,
      lessThan(tester.getRect(viewers.at(1)).left),
    );
    final notes = find.widgetWithText(InputChip, selection.first.displayName);
    await tap(tester, notes.hitTestable());
    expect(
      await pumpUntil(tester, 'Notes on the left and Plan on the right', () {
        final panes = controllers();
        return panes.length == 2 &&
            panes.first.pageCount == _organizerPageCount &&
            panes.last.pageCount == 3;
      }),
      isTrue,
    );
    expect(tester.widget<InputChip>(notes).selected, isTrue);
    final selectedPlan = find.byWidgetPredicate(
      (widget) =>
          widget is InputChip &&
          widget.selected &&
          widget.label is Text &&
          (widget.label as Text).data == selection.last.displayName,
    );
    expect(selectedPlan, findsOneWidget);
    final [left, right] = controllers();
    await showPage(left, 1);
    await showPage(right, 3);
    await capture('02-split');

    final paneBounds = tester
        .getRect(viewers.first)
        .expandToInclude(tester.getRect(viewers.last));
    WorkspaceSnapshot? splitSnapshot;
    expect(
      await pumpUntil(tester, 'save the comparison panes', () async {
        final saved = await store.load();
        final root = saved?.workspace.root;
        if (root is! ws.Split) return false;
        final first = root.first as ws.TabGroup;
        final second = root.second as ws.TabGroup;
        if (first.active?.documentKey != selection.first.documentKey ||
            second.active?.page != 2) {
          return false;
        }
        splitSnapshot = saved;
        return true;
      }),
      isTrue,
    );
    final comparison = splitSnapshot!;
    final width = paneBounds.width;
    final height = paneBounds.height;
    final windowWidth = width * (width >= 600 ? 0.43 : 0.64);
    const bottomMargin = 32.0;
    final windowHeight = math.min(
      math.min(height * 0.60, windowWidth * 1.42 + 96),
      height - bottomMargin,
    );
    final floatingWorkspace = comparison.workspace.addFloating(
      selection.last.documentKey,
      ws.counterIdGen('screenshot-float-'),
      x: (width - windowWidth) * 0.60,
      y: math.min(height * 0.36, height - windowHeight - bottomMargin),
      width: windowWidth,
      height: windowHeight,
    );
    final floatingStore = JsonWorkspaceStore(
      File('${directory.path}/floating-workspace.json'),
    );
    await floatingStore.save(
      WorkspaceSnapshot(floatingWorkspace, comparison.names),
    );

    // Capture history before resuming the floating workspace adds more opens.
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
    await tester.pumpWidget(app(workspaceStore: floatingStore));
    final resumeFloating = find
        .text(_screenshotStrings.resumeTabs(floatingWorkspace.allViews.length))
        .hitTestable();
    await waitFor(tester, resumeFloating);
    await tap(tester, resumeFloating);
    await waitForViewers(3);
    expect(find.byTooltip(_screenshotStrings.minimizeWindow), findsOneWidget);
    final [underlyingNotes, underlyingPlan, reference] = controllers();
    expect(underlyingNotes.pageCount, _organizerPageCount);
    expect(reference.document, same(underlyingPlan.document));
    expect(
      await pumpUntil(
        tester,
        'restore the underlying split pages',
        () => underlyingNotes.pageNumber == 1 && underlyingPlan.pageNumber == 3,
      ),
      isTrue,
    );
    await showPage(reference, 2);
    await capture('03-floating');

    await unmount();
    await tester.pumpWidget(app());
    await openPdfs([selection.first]);
    await chooseMenuItem(
      tester,
      find.byTooltip(_screenshotStrings.documentActions),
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
        pageLayout: PageLayoutMode.single,
      ),
    );
    await tester.pumpWidget(app());
    await openPdfs([annotationCloseUp]);
    expect(Theme.of(tester.element(viewers)).brightness, Brightness.dark);
    final controller = controllers().single;
    final pages = controller.layout.pageLayouts;
    final page = pages.first;
    expect(pages[1].top, greaterThanOrEqualTo(page.bottom));
    // Frame the PDF-space annotation bounds, converted to top-left coordinates.
    final annotations = Rect.fromLTRB(
      page.left + 47,
      page.bottom - 554,
      page.left + 507,
      page.bottom - 210,
    );
    // Include the title band and the full width of the localized paragraph.
    final frame = Rect.fromLTRB(
      page.left - 22,
      page.top,
      page.right + 22,
      annotations.bottom + 22,
    );
    final viewport = tester.getSize(viewers);
    final zoom = math.min(
      viewport.width / frame.width,
      viewport.height / frame.height,
    );
    final visibleSize = viewport / zoom;
    await controller.goToPosition(
      documentOffset: Offset(page.center.dx - visibleSize.width / 2, page.top),
      zoom: zoom,
    );
    await settle(tester);
    expect(controller.pageNumber, 1);
    expect(controller.visibleRect.top, lessThanOrEqualTo(page.top + 0.01));
    expect(controller.visibleRect.left, lessThanOrEqualTo(page.left));
    expect(controller.visibleRect.right, greaterThanOrEqualTo(page.right));
    expect(controller.visibleRect.contains(annotations.topLeft), isTrue);
    expect(controller.visibleRect.contains(annotations.bottomRight), isTrue);
    await capture('06-annotations');
    expect(adGateway.requests, 0);
    await unmount();

    final purchaseSettings = InMemorySettingsStore();
    final unpurchased = PurchaseController(
      gateway: _UnpurchasedStore(),
      settings: purchaseSettings,
    );
    addTearDown(unpurchased.dispose);
    await unpurchased.initialize();
    expect(unpurchased.isAdRemovalPurchased, isFalse);
    await tester.pumpWidget(
      RepaintBoundary(
        key: screenshotBoundary,
        child: PdfNoApp(
          locale: _locale,
          services: AppServices(
            history: InMemoryHistoryRepository(),
            fileAccess: access,
            settings: purchaseSettings,
            purchases: unpurchased,
            // With no AdsController, the home route cannot request ads.
          ),
        ),
      ),
    );
    final more = find.byTooltip(_screenshotStrings.more).hitTestable();
    await waitFor(tester, more);
    expect(
      tester.widget<HomeAdSlot>(find.byType(HomeAdSlot)).controller,
      isNull,
    );
    await chooseMenuItem(tester, more, _screenshotStrings.removeAdsAndSupport);
    await waitFor(tester, find.text(_screenshotStrings.purchasePageTitle));
    await settle(tester);
    for (final (title, price) in _UnpurchasedStore.offers.values) {
      final button = find
          .widgetWithText(
            FilledButton,
            _screenshotStrings.purchaseLabelPrice(title, price),
          )
          .hitTestable();
      expect(button, findsOneWidget);
      expect(tester.widget<FilledButton>(button).onPressed, isNotNull);
    }
    await capture('07-purchase');
    await unmount();
  }, timeout: const Timeout(Duration(minutes: 5)));
}
