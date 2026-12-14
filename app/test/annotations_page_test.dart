import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:flutter/gestures.dart'
    show PointerDeviceKind, kPrimaryButton, kPrimaryStylusButton;
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/annotations/annotation_geometry.dart';
import 'package:pdf_no_app/annotations/annotation_text.dart';
import 'package:pdf_no_app/annotations/annotations_page.dart';
import 'package:pdf_no_app/annotations/pen_presets.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/signature/signature.dart';
import 'package:pdf_no_app/signature/signature_store.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';

const _canvas = ValueKey('annotation-canvas');

Finder _button(String tooltip) => find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == tooltip,
);

class _TextSource implements AnnotationTextSource {
  const _TextSource(this.characters);

  final List<AnnotationCharacter> characters;

  @override
  Future<List<AnnotationCharacter>> loadPage(int page) async => characters;
}

class _Store implements AnnotationStore {
  final rows = <String, AnnotationDto>{};
  final deletions = <(int, String)>[];
  final listedPages = <int>[];
  final _undoStack = <Map<String, AnnotationDto>>[];
  final _redoStack = <Map<String, AnnotationDto>>[];
  bool? lastSimplifyInk;
  int _nextId = 0;

  @override
  Future<List<AnnotationDto>> listPage(int page) async {
    listedPages.add(page);
    return rows.values.where((item) => item.page == page).toList();
  }

  @override
  Future<String> add(
    AnnotationDto annotation, {
    bool simplifyInk = false,
  }) async {
    lastSimplifyInk = simplifyInk;
    _undoStack.add(Map<String, AnnotationDto>.of(rows));
    _redoStack.clear();
    final id = _nextId == 0 ? 'added' : 'added-${_nextId + 1}';
    _nextId++;
    // Like the Rust session, store the annotation under the id it assigns.
    rows[id] = AnnotationDto(
      id: id,
      page: annotation.page,
      rect: annotation.rect,
      color: annotation.color,
      opacity: annotation.opacity,
      author: annotation.author,
      contents: annotation.contents,
      subtype: annotation.subtype,
      quadPoints: annotation.quadPoints,
      strokes: annotation.strokes,
      borderWidth: annotation.borderWidth,
      text: annotation.text,
      fontSize: annotation.fontSize,
      textColor: annotation.textColor,
      borderColor: annotation.borderColor,
      icon: annotation.icon,
      unsupportedSubtype: annotation.unsupportedSubtype,
      interiorColor: annotation.interiorColor,
      lineStart: annotation.lineStart,
      lineEnd: annotation.lineEnd,
      lineStartEnding: annotation.lineStartEnding,
      lineEndEnding: annotation.lineEndEnding,
      stampPreset: annotation.stampPreset,
    );
    return id;
  }

  @override
  Future<void> update(AnnotationDto annotation) async {
    _undoStack.add(Map<String, AnnotationDto>.of(rows));
    _redoStack.clear();
    rows[annotation.id] = annotation;
  }

  @override
  Future<void> delete(int page, String id) async {
    _undoStack.add(Map<String, AnnotationDto>.of(rows));
    _redoStack.clear();
    deletions.add((page, id));
    rows.remove(id);
  }

  @override
  Future<bool> undo() async {
    if (_undoStack.isEmpty) {
      return false;
    }
    _redoStack.add(Map<String, AnnotationDto>.of(rows));
    rows
      ..clear()
      ..addAll(_undoStack.removeLast());
    return true;
  }

  @override
  Future<bool> redo() async {
    if (_redoStack.isEmpty) {
      return false;
    }
    _undoStack.add(Map<String, AnnotationDto>.of(rows));
    rows
      ..clear()
      ..addAll(_redoStack.removeLast());
    return true;
  }

  @override
  Future<bool> canUndo() async => _undoStack.isNotEmpty;

  @override
  Future<bool> canRedo() async => _redoStack.isNotEmpty;
}

AnnotationDto _existing(
  AnnotationSubtype subtype,
  String id, {
  RectDto rect = const RectDto(x1: 0, y1: 0, x2: 20, y2: 20),
}) => AnnotationDto(
  id: id,
  page: 1,
  rect: rect,
  opacity: 1,
  contents: '既存の注釈',
  author: '作成者 A',
  subtype: subtype,
  quadPoints: const [],
  strokes: const [],
  borderWidth: 0,
  fontSize: 0,
);

Future<void> _open(
  WidgetTester tester,
  _Store store, {
  bool rotated = false,
  SignatureStore? signatureStore,
  PageGeometry? geometry,
  AnnotationTextSource? textSource,
  TransformationController? transformationController,
  Future<void> Function()? refreshPreview,
  SettingsStore? settings,
  double textScale = 1,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<bool>(
                builder: (_) => AnnotationsPage<bool>(
                  title: 'サンプル.pdf',
                  initialPage: 1,
                  pages: [
                    const PageGeometry(
                      cropBox: RectDto(x1: 0, y1: 0, x2: 200, y2: 200),
                      rotation: 0,
                    ),
                    if (geometry != null)
                      geometry
                    else if (rotated)
                      const PageGeometry(
                        cropBox: RectDto(x1: 100, y1: 200, x2: 300, y2: 500),
                        rotation: 90,
                      )
                    else
                      const PageGeometry(
                        cropBox: RectDto(x1: 0, y1: 0, x2: 200, y2: 200),
                        rotation: 0,
                      ),
                  ],
                  preview: (_) => const ColoredBox(color: Colors.white),
                  store: store,
                  settings: settings,
                  signatureStore: signatureStore,
                  textSource: textSource,
                  transformationController: transformationController,
                  refreshPreview: refreshPreview,
                  canOverwrite: true,
                  save: (_) async => true,
                ),
              ),
            ),
            child: const Text('開く'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('開く'));
  await tester.pumpAndSettle();
}

Offset _at(WidgetTester tester, double x, double y) {
  final bounds = tester.getRect(find.byKey(_canvas));
  return bounds.topLeft + Offset(bounds.width * x, bounds.height * y);
}

Future<void> _showRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
}

Future<void> _pressShortcut(
  WidgetTester tester,
  List<LogicalKeyboardKey> modifiers,
  LogicalKeyboardKey key,
) async {
  for (final modifier in modifiers) {
    await tester.sendKeyDownEvent(modifier);
  }
  await tester.sendKeyDownEvent(key);
  await tester.sendKeyUpEvent(key);
  for (final modifier in modifiers.reversed) {
    await tester.sendKeyUpEvent(modifier);
  }
  await tester.pump();
  await tester.pump();
}

Future<void> _addNote(WidgetTester tester) async {
  await tester.tap(_button('付箋を追加'));
  await tester.pump();
  await tester.tapAt(_at(tester, .25, .30));
  await _showRoute(tester);
  await tester.enterText(find.byType(TextField), '確認事項');
  await tester.tap(find.text('追加'));
  await _showRoute(tester);
}

TransformationController _zoomController() {
  final controller = TransformationController();
  addTearDown(controller.dispose);
  return controller;
}

Finder _viewport(TransformationController controller) => find.ancestor(
  of: find.byKey(_canvas),
  matching: find.byWidgetPredicate(
    (widget) =>
        widget is ValueListenableBuilder<Matrix4> &&
        widget.valueListenable == controller,
  ),
);

Future<void> _zoomAtPageCenter(
  WidgetTester tester,
  TransformationController controller,
) async {
  final canvas = find.byKey(_canvas);
  final viewport = _viewport(controller);
  final center = tester.getCenter(canvas) - tester.getTopLeft(viewport);
  const scale = 1.5;
  controller.value = Matrix4.identity()
    ..setEntry(0, 0, scale)
    ..setEntry(1, 1, scale)
    ..setEntry(0, 3, center.dx * (1 - scale))
    ..setEntry(1, 3, center.dy * (1 - scale));
  await tester.pump();
}

class _SignatureStore extends SignatureStore {
  _SignatureStore()
    : super(() => throw StateError('No file in this widget test'));

  bool seen = false;

  @override
  Future<SignatureLibrary> load() async => SignatureLibrary(
    explanationSeen: seen,
    entries: [
      HandwrittenSignature(
        color: SignatureColor.navy,
        aspectRatio: 2,
        strokes: const [
          [SignaturePoint(0.1, 0.2, 0.5), SignaturePoint(0.9, 0.8, 0.5)],
        ],
      ),
    ],
  );

  @override
  Future<void> markExplanationSeen() async {
    seen = true;
  }
}

void main() {
  testWidgets('署名の配置・移動・拡大・確定と Undo / Redo', (tester) async {
    final store = _Store();
    final signatures = _SignatureStore();
    await _open(tester, store, rotated: true, signatureStore: signatures);
    await tester.tap(_button('署名'));
    await _showRoute(tester);
    await tester.tap(find.text('署名 1 · 紺'));
    await _showRoute(tester);
    expect(find.text('これは見た目の署名で、電子証明書による署名（改ざん検知）ではありません'), findsOneWidget);
    await tester.tap(find.text('確認'));
    await _showRoute(tester);
    expect(signatures.seen, isTrue);

    final canvas = tester.getRect(find.byKey(_canvas));
    final pageScale = canvas.width / 300;
    await tester.tapAt(canvas.center);
    await tester.pump();
    final move = Offset(12, 8) * pageScale;
    await tester.dragFrom(canvas.center, move, touchSlopX: 0, touchSlopY: 0);
    await tester.pump();
    await tester.dragFrom(
      canvas.center + move + const Offset(72, 36) * pageScale,
      const Offset(24, 12) * pageScale,
      touchSlopX: 0,
      touchSlopY: 0,
    );
    await tester.pump();
    expect(store.rows, isEmpty);
    await tester.tap(find.text('署名を確定'));
    await tester.pumpAndSettle();
    final ink = store.rows.values.single;
    expect(ink.author, '');
    expect(ink.contents, '手書き署名');
    expect(store.lastSimplifyInk, isTrue);
    // The drag moves the left edge to 150 - 72 + 12 = 90 pt.
    // At 90°, PDF y is display x plus the 200 pt CropBox origin.
    expect(ink.strokes.single.first.x, closeTo(188.8, 0.1));
    expect(ink.strokes.single.first.y, closeTo(306.8, 0.1));
    expect(ink.strokes.single.last.y, closeTo(441.2, 0.1));
    await tester.tap(_button('元に戻す'));
    await tester.pumpAndSettle();
    expect(store.rows, isEmpty);
    await tester.tap(_button('やり直す'));
    await tester.pumpAndSettle();
    expect(store.rows.values.single.id, ink.id);

    await tester.tap(_button('署名'));
    await _showRoute(tester);
    await tester.tap(find.text('署名 1 · 紺'));
    await _showRoute(tester);
    expect(find.text('手書き署名について'), findsNothing);
    expect(find.text('署名を確定'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  for (final (rotation, x, y) in [
    (0, .4, .55),
    (90, .45, .4),
    (180, .6, .45),
    (270, .55, .6),
  ]) {
    testWidgets('paints and selects an upright existing Note at $rotation°', (
      tester,
    ) async {
      final store = _Store();
      store.rows['note'] = _existing(
        AnnotationSubtype.text,
        'note',
        rect: const RectDto(x1: 180, y1: 295, x2: 220, y2: 335),
      );
      final controller = _zoomController();
      await _open(
        tester,
        store,
        geometry: PageGeometry(
          cropBox: const RectDto(x1: 100, y1: 200, x2: 300, y2: 500),
          rotation: rotation,
        ),
        transformationController: controller,
      );

      final canvas = find.byKey(_canvas);
      final paint = find
          .descendant(
            of: canvas,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is CustomPaint && widget.foregroundPainter != null,
            ),
          )
          .first;
      void expectIcon(double zoom) {
        final size = tester.getSize(canvas);
        final anchor = Offset(size.width * x, size.height * y);
        Offset at(double dx, double dy) =>
            anchor + Offset(dx / zoom, dy / zoom);
        final painter = tester.widget<CustomPaint>(paint).foregroundPainter!;
        expect(
          (Canvas canvas) => painter.paint(canvas, size),
          paints..path(
            color: Colors.amber,
            includes: [at(1, 1), at(19, 19)],
            excludes: [at(19, 1), at(-1, 1), at(21, 10)],
          ),
        );
      }

      expectIcon(1);
      await _zoomAtPageCenter(tester, controller);
      expectIcon(1.5);
      final anchor = _at(tester, x, y);
      await tester.tapAt(anchor + const Offset(25, 10));
      await tester.pump();
      expect(find.text('付箋の内容'), findsNothing);

      await tester.tapAt(anchor + const Offset(10, 10));
      await _showRoute(tester);
      expect(find.text('付箋の内容'), findsOneWidget);
      expect(find.textContaining('既存の注釈'), findsOneWidget);

      await tester.tap(_button('削除'));
      await _showRoute(tester);
      expect(store.deletions, [(1, 'note')]);
    }, timeout: const Timeout(Duration(seconds: 60)));
  }

  testWidgets('places a Note at the same PDF coordinate while zoomed', (
    tester,
  ) async {
    final store = _Store();
    final controller = _zoomController();
    await _open(tester, store, transformationController: controller);
    await _zoomAtPageCenter(tester, controller);
    await _addNote(tester);

    final rect = store.rows.values.single.rect;
    expect(rect.x1, closeTo(50, .001));
    expect(rect.y2, closeTo(140, .001));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('draws at 2 pt without panning while zoomed', (tester) async {
    final store = _Store();
    final controller = _zoomController();
    await _open(tester, store, transformationController: controller);
    await tester.tap(_button('手書き'));
    await tester.pump();
    await _zoomAtPageCenter(tester, controller);
    final before = controller.value.clone();
    final start = _at(tester, .25, .25);
    await tester.dragFrom(start, _at(tester, .75, .75) - start);
    await tester.pump();

    expect(controller.value.storage, orderedEquals(before.storage));
    final ink = store.rows.values.single;
    expect(ink.subtype, AnnotationSubtype.ink);
    expect(ink.borderWidth, 2);
    final stroke = ink.strokes.single;
    expect(stroke.first.x, closeTo(50, .001));
    expect(stroke.first.y, closeTo(150, .001));
    expect(stroke.last.x, closeTo(150, .001));
    expect(stroke.last.y, closeTo(50, .001));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('switches a draft stroke to two-finger navigation', (
    tester,
  ) async {
    final store = _Store();
    final controller = _zoomController();
    await _open(tester, store, transformationController: controller);
    await tester.tap(_button('手書き'));
    await tester.pump();
    final center = tester.getCenter(find.byKey(_canvas));
    final first = await tester.startGesture(center - const Offset(20, 0));
    await first.moveBy(const Offset(-30, 0));
    final second = await tester.startGesture(center + const Offset(50, 0));
    await first.moveBy(const Offset(-30, 0));
    await second.moveBy(const Offset(30, 0));
    await tester.pump();
    expect(controller.value.getMaxScaleOnAxis(), closeTo(1.6, .001));

    final before = controller.value.clone();
    await first.moveBy(const Offset(0, 30));
    await second.moveBy(const Offset(0, 30));
    await tester.pump();
    expect(
      controller.value.entry(1, 3),
      closeTo(before.entry(1, 3) + 30, .001),
    );
    await second.up();
    await first.moveBy(const Offset(0, 30));
    await first.up();
    await tester.pump();
    expect(store.rows, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('pans with one finger in viewing mode', (tester) async {
    final controller = _zoomController();
    await _open(tester, _Store(), transformationController: controller);
    await _zoomAtPageCenter(tester, controller);
    final initialY = controller.value.entry(1, 3);
    await tester.dragFrom(
      tester.getCenter(find.byKey(_canvas)),
      const Offset(0, 40),
    );
    await tester.pump();
    expect(controller.value.getMaxScaleOnAxis(), 1.5);
    expect(controller.value.entry(1, 3), closeTo(initialY + 40, .001));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('constrains the zoomed page after the viewport resizes', (
    tester,
  ) async {
    final controller = _zoomController();
    await _open(tester, _Store(), transformationController: controller);
    await _zoomAtPageCenter(tester, controller);
    final before = controller.value.entry(1, 3);

    await tester.binding.setSurfaceSize(const Size(400, 900));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pump();
    await tester.pump();

    final page = tester.getRect(find.byKey(_canvas));
    final viewport = tester.getRect(_viewport(controller));
    expect(controller.value.getMaxScaleOnAxis(), 1.5);
    expect(controller.value.entry(1, 3), isNot(closeTo(before, .001)));
    expect(page.center.dy, closeTo(viewport.center.dy, .001));
    expect(page.left, lessThanOrEqualTo(viewport.left + .001));
    expect(page.right, greaterThanOrEqualTo(viewport.right - .001));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('keeps a stylus stroke when a touch arrives', (tester) async {
    final store = _Store();
    final controller = _zoomController();
    await _open(tester, store, transformationController: controller);
    await tester.tap(_button('手書き'));
    await tester.pump();

    final start = _at(tester, .25, .25);
    final end = _at(tester, .75, .75);
    final pen = await tester.startGesture(
      start,
      kind: PointerDeviceKind.stylus,
    );
    final touch = await tester.startGesture(_at(tester, .5, .5));
    await pen.moveTo(end);
    await touch.moveBy(const Offset(-30, 0));
    await pen.up();
    await touch.up();
    await tester.pump();

    final stroke = store.rows.values.single.strokes.single;
    expect(stroke, hasLength(2));
    expect(stroke.first.x, closeTo(50, .001));
    expect(stroke.last.x, closeTo(150, .001));
    expect(controller.value.isIdentity(), isTrue);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('draws with the stylus side button held', (tester) async {
    final store = _Store();
    await _open(tester, store);
    await tester.tap(_button('手書き'));
    await tester.pump();

    final pen = await tester.startGesture(
      _at(tester, .25, .25),
      kind: PointerDeviceKind.stylus,
      buttons: kPrimaryButton | kPrimaryStylusButton,
    );
    await pen.moveTo(_at(tester, .75, .75));
    await pen.up();
    await tester.pump();

    expect(store.rows.values.single.strokes.single, hasLength(2));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('pans past touch slop without placing a Note', (tester) async {
    final store = _Store();
    final controller = _zoomController();
    await _open(tester, store, transformationController: controller);
    await tester.tap(_button('付箋を追加'));
    await tester.pump();
    await _zoomAtPageCenter(tester, controller);

    final before = controller.value.clone();
    final drag = await tester.startGesture(_at(tester, .5, .5));
    await drag.moveBy(const Offset(0, 4));
    await tester.pump();
    expect(controller.value.storage, orderedEquals(before.storage));

    await drag.moveBy(const Offset(0, 36));
    await drag.up();
    await _showRoute(tester);
    expect(
      controller.value.entry(1, 3),
      closeTo(before.entry(1, 3) + 40, .001),
    );
    expect(find.text('付箋の内容'), findsNothing);
    expect(store.rows, isEmpty);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('saves a single ink point on tap', (tester) async {
    final store = _Store();
    await _open(tester, store);
    await tester.tap(_button('手書き'));
    await tester.pump();
    await tester.tapAt(_at(tester, .25, .25));
    await tester.pump();

    final ink = store.rows.values.single;
    expect(ink.subtype, AnnotationSubtype.ink);
    final point = ink.strokes.single.single;
    expect(point.x, closeTo(50, .001));
    expect(point.y, closeTo(150, .001));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('skips tiny pinch spans and limits each scale change', (
    tester,
  ) async {
    final controller = _zoomController();
    await _open(tester, _Store(), transformationController: controller);
    final center = _at(tester, .5, .5);
    final first = await tester.startGesture(center);
    final second = await tester.startGesture(center + const Offset(2, 0));

    await second.moveTo(center + const Offset(12, 0));
    expect(controller.value.getMaxScaleOnAxis(), 1);
    await second.moveTo(center + const Offset(120, 0));
    expect(controller.value.getMaxScaleOnAxis(), 2);
    await second.moveTo(center + const Offset(180, 0));
    expect(controller.value.getMaxScaleOnAxis(), 2);
    await second.moveTo(center + const Offset(4, 0));
    expect(controller.value.getMaxScaleOnAxis(), 2);

    await second.up();
    await first.up();
    await tester.pump();
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('fits the page again on reset and page change', (tester) async {
    final controller = _zoomController();
    await _open(tester, _Store(), transformationController: controller);
    final fitted = tester.getRect(find.byKey(_canvas));
    await _zoomAtPageCenter(tester, controller);
    expect(
      tester.getRect(find.byKey(_canvas)).width,
      greaterThan(fitted.width),
    );

    await tester.tap(_button('ページ全体を表示'));
    await tester.pump();
    expect(controller.value.isIdentity(), isTrue);
    expect(tester.getRect(find.byKey(_canvas)), fitted);

    await _zoomAtPageCenter(tester, controller);
    await tester.tap(_button('前のページ'));
    await tester.pump();
    expect(controller.value.isIdentity(), isTrue);
    expect(find.text('1 / 2'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('adds a Note at the tapped PDF coordinate', (tester) async {
    final store = _Store();
    await _open(tester, store);
    await _addNote(tester);

    final note = store.rows.values.single;
    expect(note.page, 1);
    expect(note.subtype, AnnotationSubtype.text);
    expect(note.icon, 'Note');
    expect(note.contents, '確認事項');
    expect(note.rect.x1, closeTo(50, .001));
    expect(note.rect.y2, closeTo(140, .001));
    expect(note.rect.x2 - note.rect.x1, closeTo(20, .001));
    expect(note.rect.y2 - note.rect.y1, closeTo(20, .001));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('manages and restores pen presets on a narrow screen', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final settings = InMemorySettingsStore();
    final store = _Store();
    const custom = 'ピンク、太さ 8 pt、不透明度 60%';

    await _open(tester, store, settings: settings, textScale: 1.3);
    await tester.tap(_button('手書き'));
    await tester.pumpAndSettle();
    await tester.tap(_button('プリセットを管理'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('プリセットを追加'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('プリセットを追加'));
    await tester.pumpAndSettle();

    for (final (current, target) in [
      ('黒', 'ピンク'),
      ('2 pt', '8 pt'),
      ('100%', '60%'),
    ]) {
      await tester.tap(find.text(current));
      await tester.pumpAndSettle();
      await tester.tap(find.text(target).last);
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text('追加'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(_button('4 番目を上へ'));
    await tester.pumpAndSettle();
    await tester.tap(_button('4 番目を上へ'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(_button('2 番目を削除'));
    await tester.pumpAndSettle();
    await tester.tap(_button('2 番目を削除'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(_button(custom)).isSelected, isTrue);
    expect(_button('青、太さ 2 pt、不透明度 100%'), findsNothing);
    expect(tester.takeException(), isNull);

    await tester.tap(_button('黒、太さ 2 pt、不透明度 100%'));
    await tester.pumpAndSettle();
    await tester.tap(_button(custom));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('戻る'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('開く'));
    await tester.pumpAndSettle();
    await tester.tap(_button('手書き'));
    await tester.pumpAndSettle();
    expect(tester.widget<IconButton>(_button(custom)).isSelected, isTrue);

    final saved = await settings.loadPenPresets();
    expect(saved.ink.items.map((preset) => preset.color), [
      PenColor.black,
      PenColor.pink,
      PenColor.red,
    ]);
    final start = _at(tester, .25, .25);
    await tester.dragFrom(start, _at(tester, .75, .75) - start);
    await tester.pump();
    final ink = store.rows.values.single;
    expect(ink.color?.r, 1);
    expect(ink.opacity, .6);
    expect(ink.borderWidth, 8);
    expect(tester.takeException(), isNull);
  });

  testWidgets('applies the selected highlight preset to the saved quad', (
    tester,
  ) async {
    final store = _Store();
    await _open(
      tester,
      store,
      textSource: const _TextSource([
        (text: 'あ', rect: RectDto(x1: 20, y1: 140, x2: 40, y2: 160)),
      ]),
    );
    await tester.tap(_button('ハイライト'));
    await tester.pumpAndSettle();
    await tester.tap(_button('ピンク、太さ（追加幅） 4 pt、不透明度 50%'));
    await tester.pumpAndSettle();
    final start = _at(tester, .125, .25);
    await tester.dragFrom(start, _at(tester, .26, .29) - start);
    await tester.pump();
    final highlight = store.rows.values.single;
    expect(highlight.subtype, AnnotationSubtype.highlight);
    expect(highlight.color?.g, closeTo(105 / 255, .0001));
    expect(highlight.opacity, .5);
    expect(highlight.rect, const RectDto(x1: 20, y1: 138, x2: 40, y2: 162));
    expect(highlight.quadPoints.single.points.first.y, 162);
  });

  testWidgets('uses the default highlight preset for a saved quad', (
    tester,
  ) async {
    final store = _Store();
    await _open(
      tester,
      store,
      textSource: const _TextSource([
        (text: 'あ', rect: RectDto(x1: 20, y1: 140, x2: 40, y2: 160)),
      ]),
    );
    await tester.tap(_button('ハイライト'));
    await tester.pumpAndSettle();
    final start = _at(tester, .125, .25);
    await tester.dragFrom(start, _at(tester, .26, .29) - start);
    await tester.pump();
    final highlight = store.rows.values.single;
    expect(highlight.color, const ColorDto(r: 1, g: 1, b: 0));
    expect(highlight.opacity, .5);
  });

  testWidgets('creates underline and strikeout with markup history', (
    tester,
  ) async {
    final store = _Store();
    await _open(
      tester,
      store,
      textSource: const _TextSource([
        (text: 'あ', rect: RectDto(x1: 20, y1: 140, x2: 40, y2: 160)),
        (text: 'い', rect: RectDto(x1: 40, y1: 140, x2: 60, y2: 160)),
      ]),
    );
    await tester.tap(_button('下線'));
    await tester.pumpAndSettle();
    await tester.tap(_button('青、線幅 3 pt、不透明度 100%'));
    await tester.pumpAndSettle();
    var start = _at(tester, .125, .25);
    await tester.dragFrom(start, _at(tester, .30, .30) - start);
    await tester.pump();

    final underline = store.rows.values.single;
    expect(underline.subtype, AnnotationSubtype.underline);
    expect(underline.color, const ColorDto(r: 0, g: 0, b: 1));
    expect(underline.opacity, 1);
    expect(underline.borderWidth, 3);
    expect(underline.contents, 'あい');
    expect(underline.quadPoints.single.points, hasLength(4));

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    expect(find.text('下線'), findsOneWidget);
    // The annotation list keeps animating (as in the other list tests), so use
    // fixed pumps instead of pumpAndSettle.
    await tester.tap(find.byKey(const ValueKey('annotation-color-added')));
    await _showRoute(tester);
    await tester.tap(find.text('赤').last);
    await _showRoute(tester);
    expect(store.rows['added']?.color, const ColorDto(r: 1, g: 0, b: 0));
    await tester.binding.handlePopRoute();
    await _showRoute(tester);

    await tester.tap(_button('元に戻す'));
    await tester.pump();
    await tester.pump();
    expect(store.rows['added']?.color, const ColorDto(r: 0, g: 0, b: 1));
    await tester.tap(_button('やり直す'));
    await tester.pump();
    await tester.pump();
    expect(store.rows['added']?.color, const ColorDto(r: 1, g: 0, b: 0));

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    await tester.tap(_button('削除'));
    await _showRoute(tester);
    expect(store.rows, isEmpty);
    await tester.tap(_button('元に戻す'));
    await tester.pump();
    await tester.pump();
    expect(store.rows.keys, ['added']);
    await tester.tap(_button('やり直す'));
    await tester.pump();
    await tester.pump();
    expect(store.rows, isEmpty);

    await tester.tap(_button('取り消し線'));
    await tester.pumpAndSettle();
    start = _at(tester, .125, .25);
    await tester.dragFrom(start, _at(tester, .30, .30) - start);
    await tester.pump();
    final strikeOut = store.rows.values.single;
    expect(strikeOut.subtype, AnnotationSubtype.strikeOut);
    expect(strikeOut.color, const ColorDto(r: 1, g: 0, b: 0));
    expect(strikeOut.opacity, 1);
    expect(strikeOut.borderWidth, 2);
    expect(strikeOut.quadPoints.single.points, hasLength(4));

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    expect(find.text('取り消し線'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _showRoute(tester);
    await tester.tap(_button('元に戻す'));
    await tester.pump();
    await tester.pump();
    expect(store.rows, isEmpty);
    await tester.tap(_button('やり直す'));
    await tester.pump();
    await tester.pump();
    expect(store.rows.values.single.subtype, AnnotationSubtype.strikeOut);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('selects markup tools on a 320 dp screen', (tester) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await _open(
      tester,
      _Store(),
      textSource: const _TextSource([
        (text: 'あ', rect: RectDto(x1: 20, y1: 140, x2: 40, y2: 160)),
      ]),
    );
    for (final (tool, preset) in [
      ('下線', '青、線幅 2 pt、不透明度 100%'),
      ('取り消し線', '赤、線幅 2 pt、不透明度 100%'),
    ]) {
      final button = _button(tool);
      expect(tester.widget<IconButton>(button).onPressed, isNotNull);
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(tester.widget<IconButton>(button).isSelected, isTrue);
      expect(tester.widget<IconButton>(_button(preset)).isSelected, isTrue);
    }
    await tester.ensureVisible(_button('下線'));
    await tester.tap(_button('下線'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<IconButton>(_button('青、線幅 2 pt、不透明度 100%')).isSelected,
      isTrue,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('creates shapes and stamps through the 320 dp toolbar', (
    tester,
  ) async {
    await tester.binding.setSurfaceSize(const Size(320, 480));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = _Store();
    await _open(tester, store, rotated: true);
    final canvas = find.byKey(_canvas);
    for (final (label, subtype) in [
      ('四角形', AnnotationSubtype.square),
      ('楕円', AnnotationSubtype.circle),
      ('直線', AnnotationSubtype.line),
      ('矢印', AnnotationSubtype.line),
    ]) {
      await tester.tap(find.byTooltip('図形'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();

      final origin = tester.getCenter(canvas) - const Offset(30, 20);
      final delta = subtype == AnnotationSubtype.line
          ? const Offset(60, 0)
          : const Offset(60, 40);
      await tester.dragFrom(origin, delta);
      await tester.pumpAndSettle();
      final created = store.rows.values.last;
      expect(created.subtype, subtype);
      expect(created.color, isNotNull);
      expect(created.borderWidth, greaterThan(0));
      expect(created.lineEndEnding, label == '矢印' ? 'OpenArrow' : null);
      if (subtype == AnnotationSubtype.line) {
        expect(created.lineStart!.x, closeTo(created.lineEnd!.x, .01));
        expect(created.lineStart!.y, lessThan(created.lineEnd!.y));
        expect(created.rect.x2, greaterThan(created.rect.x1));
      }
    }

    for (final label in ['確認済', '承認', '済', '重要', '下書き']) {
      await tester.tap(find.byTooltip('スタンプ'));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(canvas);
      await tester.pumpAndSettle();
      final stamp = store.rows.values.last;
      expect(stamp.subtype, AnnotationSubtype.stamp);
      expect(stamp.stampPreset, label);
      expect(stamp.rect.x2 - stamp.rect.x1, closeTo(96, .01));
      expect(stamp.rect.y2 - stamp.rect.y1, closeTo(32, .01));
    }
    expect(store.rows, hasLength(9));
    final lastStamp = store.rows.values.last;
    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    final deleteStamp = find.byKey(
      ValueKey('annotation-delete-${lastStamp.id}'),
    );
    await tester.scrollUntilVisible(deleteStamp, 140);
    await tester.tap(deleteStamp);
    await _showRoute(tester);
    expect(store.rows, hasLength(8));
    await tester.tap(_button('元に戻す'));
    await _showRoute(tester);
    expect(store.rows[lastStamp.id]?.stampPreset, '下書き');
    await tester.tap(_button('やり直す'));
    await _showRoute(tester);
    expect(store.rows, hasLength(8));
    expect(tester.takeException(), isNull);
  });

  testWidgets('moves and deletes an arrow with undo and redo', (tester) async {
    final store = _Store();
    await _open(tester, store);
    final canvas = find.byKey(_canvas);
    await tester.tap(find.byTooltip('図形'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('矢印'));
    await tester.pumpAndSettle();
    await tester.dragFrom(
      tester.getCenter(canvas) - const Offset(30, 0),
      const Offset(60, 0),
    );
    await tester.pumpAndSettle();
    final original = store.rows.values.single;

    await tester.tap(_button('元に戻す'));
    await tester.pumpAndSettle();
    expect(store.rows, isEmpty);
    await tester.tap(_button('やり直す'));
    await tester.pumpAndSettle();
    expect(store.rows.values.single.rect, original.rect);

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    await tester.tap(find.byKey(ValueKey('annotation-move-${original.id}')));
    await _showRoute(tester);
    expect(find.text('注釈をドラッグして移動'), findsOneWidget);
    await tester.drag(canvas, const Offset(0, 50));
    await _showRoute(tester);
    final moved = store.rows.values.single;
    expect(moved.lineStart!.y, lessThan(original.lineStart!.y));
    expect(
      moved.lineEnd!.y - original.lineEnd!.y,
      closeTo(moved.lineStart!.y - original.lineStart!.y, .01),
    );
    expect(moved.lineEndEnding, 'OpenArrow');

    await tester.tap(_button('元に戻す'));
    await _showRoute(tester);
    expect(store.rows.values.single.rect, original.rect);
    await tester.tap(_button('やり直す'));
    await _showRoute(tester);
    expect(store.rows.values.single.rect, moved.rect);

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    await tester.tap(find.byKey(ValueKey('annotation-delete-${original.id}')));
    await _showRoute(tester);
    expect(store.rows, isEmpty);
    await tester.tap(_button('元に戻す'));
    await _showRoute(tester);
    expect(store.rows.values.single.rect, moved.rect);
    await tester.tap(_button('やり直す'));
    await _showRoute(tester);
    expect(store.rows, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('maps the pen gesture to a PDF ink stroke', (tester) async {
    final store = _Store();
    await _open(tester, store);
    await tester.tap(_button('手書き'));
    await tester.pump();
    await tester.tap(_button('青、太さ 2 pt、不透明度 100%'));
    await tester.pumpAndSettle();

    final start = _at(tester, .25, .25);
    final end = _at(tester, .75, .75);
    await tester.dragFrom(start, end - start);
    await tester.pump();

    final ink = store.rows.values.single;
    expect(ink.page, 1);
    expect(ink.subtype, AnnotationSubtype.ink);
    expect(ink.borderWidth, 2);
    expect(ink.color, const ColorDto(r: 0, g: 0, b: 1));
    final stroke = ink.strokes.single;
    expect(stroke.first.x, closeTo(50, .001));
    expect(stroke.first.y, closeTo(150, .001));
    expect(stroke.last.x, closeTo(150, .001));
    expect(stroke.last.y, closeTo(50, .001));
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('deletes a listed annotation and protects unsupported ones', (
    tester,
  ) async {
    final store = _Store();
    store.rows['note'] = _existing(AnnotationSubtype.text, 'note');
    store.rows['other'] = _existing(AnnotationSubtype.unsupported, 'other');
    await _open(tester, store);
    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);

    expect(find.textContaining('作成者 A'), findsNWidgets(2));
    expect(find.textContaining('この種類は編集できません'), findsOneWidget);
    await tester.tap(_button('削除'));
    await _showRoute(tester);

    expect(store.deletions, [(1, 'note')]);
    expect(store.rows.keys, ['other']);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('asks before discarding unsaved changes', (tester) async {
    await _open(tester, _Store());
    await _addNote(tester);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('注釈の変更を破棄しますか？'), findsOneWidget);

    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(find.byKey(_canvas), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('破棄'));
    await tester.pumpAndSettle();
    expect(find.text('開く'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('adds multiline FreeText in a dragged box on a rotated page', (
    tester,
  ) async {
    final store = _Store();
    await _open(tester, store, rotated: true);
    await tester.tap(_button('テキスト'));
    await tester.pump();
    final start = _at(tester, .75, .6);
    await tester.dragFrom(start, _at(tester, .25, .25) - start);
    await _showRoute(tester);
    expect(store.rows, isEmpty);

    await tester.enterText(find.byType(TextField), '日本語\nABC');
    await tester.tap(find.text('12 pt'));
    await _showRoute(tester);
    await tester.tap(find.text('18 pt').last);
    await _showRoute(tester);
    await tester.tap(find.text('黒'));
    await _showRoute(tester);
    await tester.tap(find.text('青').last);
    await _showRoute(tester);
    await tester.tap(find.text('追加'));
    await _showRoute(tester);

    final annotation = store.rows.values.single;
    expect(annotation.page, 1);
    expect(annotation.subtype, AnnotationSubtype.freeText);
    expect(annotation.text, '日本語\nABC');
    expect(annotation.contents, annotation.text);
    expect(annotation.fontSize, 18);
    expect(annotation.textColor, const ColorDto(r: 0, g: 0, b: 1));
    expect(annotation.color, isNull);
    expect(annotation.borderColor, isNull);
    expect(annotation.borderWidth, 0);
    expect(annotation.rect.x1, closeTo(150, .001));
    expect(annotation.rect.y1, closeTo(275, .001));
    expect(annotation.rect.x2, closeTo(220, .001));
    expect(annotation.rect.y2, closeTo(425, .001));

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    expect(find.text('テキスト'), findsOneWidget);
    expect(find.textContaining('日本語\nABC'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('adds a 160 by 48 point text box on tap', (tester) async {
    final store = _Store();
    await _open(tester, store);
    await tester.tap(_button('テキスト'));
    await tester.pump();
    await tester.tapAt(_at(tester, .75, .9));
    await _showRoute(tester);
    await tester.enterText(find.byType(TextField), '端のテキスト');
    await tester.tap(find.text('追加'));
    await _showRoute(tester);
    expect(
      store.rows.values.single.rect,
      const RectDto(x1: 40, y1: 0, x2: 200, y2: 48),
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('commits a multiline highlight on drag end and can delete it', (
    tester,
  ) async {
    final store = _Store();
    await _open(
      tester,
      store,
      textSource: const _TextSource([
        (text: 'あ', rect: RectDto(x1: 20, y1: 140, x2: 30, y2: 160)),
        (text: 'い', rect: RectDto(x1: 30, y1: 142, x2: 40, y2: 158)),
        (text: '\n', rect: null),
        (text: 'う', rect: RectDto(x1: 50, y1: 100, x2: 65, y2: 120)),
      ]),
    );
    await tester.tap(_button('ハイライト'));
    await tester.pump();
    final gesture = await tester.startGesture(_at(tester, .125, .25));
    await gesture.moveTo(_at(tester, .30, .45));
    await tester.pump();
    expect(store.rows, isEmpty);
    await gesture.up();
    await tester.pump();

    final annotation = store.rows.values.single;
    expect(annotation.page, 1);
    expect(annotation.subtype, AnnotationSubtype.highlight);
    expect(annotation.contents, 'あい\nう');
    expect(annotation.color, const ColorDto(r: 1, g: 1, b: 0));
    // Highlighter default: yellow at 50% (owner instruction 2026-12-11).
    expect(annotation.opacity, .5);
    expect(annotation.rect, const RectDto(x1: 20, y1: 100, x2: 65, y2: 160));
    expect(annotation.quadPoints.map((quad) => quad.points), const [
      [
        PointDto(x: 20, y: 160),
        PointDto(x: 40, y: 160),
        PointDto(x: 20, y: 140),
        PointDto(x: 40, y: 140),
      ],
      [
        PointDto(x: 50, y: 120),
        PointDto(x: 65, y: 120),
        PointDto(x: 50, y: 100),
        PointDto(x: 65, y: 100),
      ],
    ]);

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    expect(find.text('ハイライト'), findsOneWidget);
    expect(find.textContaining('あい\nう'), findsOneWidget);
    await tester.tap(_button('削除'));
    await _showRoute(tester);
    expect(store.deletions, [(1, 'added')]);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('disables highlighting on a page without text', (tester) async {
    await _open(tester, _Store(), textSource: const _TextSource([]));
    expect(find.text('このページには選択できる文字がありません'), findsOneWidget);
    expect(tester.widget<IconButton>(_button('ハイライト')).onPressed, isNull);
    expect(tester.widget<IconButton>(_button('テキスト')).onPressed, isNotNull);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets(
    'enables annotation tools and places a note on an offset rotated page',
    (tester) async {
      final store = _Store();
      await _open(
        tester,
        store,
        rotated: true,
        textSource: const _TextSource([
          (text: 'A', rect: RectDto(x1: 120, y1: 240, x2: 130, y2: 260)),
        ]),
      );
      for (final tool in ['付箋を追加', '手書き', 'テキスト', 'ハイライト']) {
        expect(tester.widget<IconButton>(_button(tool)).onPressed, isNotNull);
      }
      await _addNote(tester);
      final rect = store.rows.values.single.rect;
      expect(rect.x1, closeTo(160, .001));
      expect(rect.y1, closeTo(255, .001));
      expect(rect.x2, closeTo(180, .001));
      expect(rect.y2, closeTo(275, .001));

      await tester.tapAt(_at(tester, .25, .30) + const Offset(10, 10));
      await _showRoute(tester);
      expect(find.textContaining('確認事項'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
    },
    timeout: const Timeout(Duration(seconds: 60)),
  );

  testWidgets('updates store, display, preview, and buttons on undo and redo', (
    tester,
  ) async {
    final store = _Store();
    var refreshCount = 0;
    await _open(
      tester,
      store,
      refreshPreview: () async {
        refreshCount++;
      },
    );

    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNull);

    await _addNote(tester);
    expect(store.rows.keys, ['added']);
    expect(store.rows['added']?.id, 'added');
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNotNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNull);

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    expect(find.textContaining('確認事項'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _showRoute(tester);

    store.listedPages.clear();
    await tester.tap(_button('元に戻す'));
    await tester.pump();
    await tester.pump();

    expect(store.rows, isEmpty);
    expect(refreshCount, 1);
    // 一覧の読み直しと付箋（C15 で Flutter 描画）の読み直しで 2 回。
    expect(store.listedPages, [1, 1]);
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNotNull);

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    expect(find.text('注釈はありません'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _showRoute(tester);

    store.listedPages.clear();
    await tester.tap(_button('やり直す'));
    await tester.pump();
    await tester.pump();

    expect(store.rows.keys, ['added']);
    expect(refreshCount, 2);
    expect(store.listedPages, [1, 1]);
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNotNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNull);

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    expect(find.textContaining('確認事項'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await _showRoute(tester);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('reloads current page without moving on cross-page undo', (
    tester,
  ) async {
    final store = _Store();
    var refreshCount = 0;
    await _open(
      tester,
      store,
      refreshPreview: () async {
        refreshCount++;
      },
    );

    await _addNote(tester);
    expect(store.rows.values.single.page, 1);

    await tester.tap(_button('前のページ'));
    await tester.pump();
    expect(find.text('1 / 2'), findsOneWidget);

    store.listedPages.clear();
    await tester.tap(_button('元に戻す'));
    await tester.pump();
    await tester.pump();

    expect(store.rows, isEmpty);
    expect(find.text('1 / 2'), findsOneWidget);
    expect(store.listedPages, [0, 0]);
    expect(refreshCount, 1);

    // Undo after an edit still treats the session as having unsaved changes.
    await tester.binding.handlePopRoute();
    await _showRoute(tester);
    expect(find.text('注釈の変更を破棄しますか？'), findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('restores a deleted annotation on undo', (tester) async {
    final store = _Store();
    store.rows['note'] = _existing(AnnotationSubtype.text, 'note');
    await _open(tester, store);

    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNull);

    await tester.tap(_button('注釈一覧'));
    await _showRoute(tester);
    await tester.tap(_button('削除'));
    await _showRoute(tester);

    expect(store.rows, isEmpty);
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNotNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNull);

    await tester.tap(_button('元に戻す'));
    await tester.pump();
    await tester.pump();

    expect(store.rows.keys, ['note']);
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNotNull);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('supports keyboard shortcuts for undo and redo', (tester) async {
    final store = _Store();
    await _open(tester, store);
    await _addNote(tester);
    expect(store.rows.keys, ['added']);

    await _pressShortcut(tester, [
      LogicalKeyboardKey.controlLeft,
    ], LogicalKeyboardKey.keyZ);
    expect(store.rows, isEmpty);
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNotNull);

    await _pressShortcut(tester, [
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.shiftLeft,
    ], LogicalKeyboardKey.keyZ);
    expect(store.rows.keys, ['added']);
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNotNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNull);

    await _pressShortcut(tester, [
      LogicalKeyboardKey.metaLeft,
    ], LogicalKeyboardKey.keyZ);
    expect(store.rows, isEmpty);
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNotNull);

    await _pressShortcut(tester, [
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.shiftLeft,
    ], LogicalKeyboardKey.keyZ);
    expect(store.rows.keys, ['added']);
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNotNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNull);

    await _pressShortcut(tester, [
      LogicalKeyboardKey.controlLeft,
    ], LogicalKeyboardKey.keyZ);
    expect(store.rows, isEmpty);

    await _pressShortcut(tester, [
      LogicalKeyboardKey.controlLeft,
    ], LogicalKeyboardKey.keyY);
    expect(store.rows.keys, ['added']);
    expect(tester.widget<IconButton>(_button('元に戻す')).onPressed, isNotNull);
    expect(tester.widget<IconButton>(_button('やり直す')).onPressed, isNull);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
