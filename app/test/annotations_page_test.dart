import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/annotations/annotations_page.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';

const _canvas = ValueKey('annotation-canvas');

class _Store implements AnnotationStore {
  final rows = <String, AnnotationDto>{};
  final deletions = <(int, String)>[];

  @override
  Future<List<AnnotationDto>> listPage(int page) async =>
      rows.values.where((item) => item.page == page).toList();

  @override
  Future<String> add(AnnotationDto annotation) async {
    rows['added'] = annotation;
    return 'added';
  }

  @override
  Future<void> delete(int page, String id) async {
    deletions.add((page, id));
    rows.remove(id);
  }
}

AnnotationDto _existing(AnnotationSubtype subtype, String id) => AnnotationDto(
  id: id,
  page: 1,
  rect: const RectDto(x1: 0, y1: 0, x2: 20, y2: 20),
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
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<bool>(
                builder: (_) => AnnotationsPage<bool>(
                  title: 'サンプル.pdf',
                  initialPage: 1,
                  pages: [
                    (size: const Size(200, 200), rotated: false),
                    (size: const Size(200, 200), rotated: rotated),
                  ],
                  preview: (_) => const ColoredBox(color: Colors.white),
                  store: store,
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

Future<void> _addNote(WidgetTester tester) async {
  await tester.tap(find.byTooltip('付箋を追加'));
  await tester.pump();
  await tester.tapAt(_at(tester, .25, .30));
  await _showRoute(tester);
  await tester.enterText(find.byType(TextField), '確認事項');
  await tester.tap(find.text('追加'));
  await _showRoute(tester);
}

void main() {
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

  testWidgets('maps the pen gesture to a PDF ink stroke', (tester) async {
    final store = _Store();
    await _open(tester, store);
    await tester.tap(find.byTooltip('手書き'));
    await tester.pump();
    await tester.tap(find.text('黒'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('青').last);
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
    await tester.tap(find.byTooltip('注釈一覧'));
    await _showRoute(tester);

    expect(find.textContaining('作成者 A'), findsNWidgets(2));
    expect(find.textContaining('この種類は編集できません'), findsOneWidget);
    await tester.tap(find.byTooltip('削除'));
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

  testWidgets('disables both tools on a rotated page', (tester) async {
    await _open(tester, _Store(), rotated: true);
    expect(find.text('回転したページには注釈を追加できません。'), findsOneWidget);
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '付箋を追加',
            ),
          )
          .onPressed,
      isNull,
    );
    expect(
      tester
          .widget<IconButton>(
            find.byWidgetPredicate(
              (widget) => widget is IconButton && widget.tooltip == '手書き',
            ),
          )
          .onPressed,
      isNull,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));
}
