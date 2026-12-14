import 'package:pdf_no_app/l10n/app_localizations.dart';

import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/annotations/annotation_geometry.dart';
import 'package:pdf_no_app/forms/form_store.dart';
import 'package:pdf_no_app/forms/forms_page.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';
import 'package:pdf_no_app/src/rust/api/forms_api.dart';

const _timeout = Timeout(Duration(seconds: 60));
const _options = [
  FormOptionDto(exportValue: 'a', displayName: 'Alpha'),
  FormOptionDto(exportValue: 'b', displayName: 'Beta'),
];

FormFieldDto _field(
  String name,
  String kind, {
  int page = 0,
  double top = 340,
  bool readOnly = false,
  bool required = false,
  bool multiSelect = false,
  bool small = false,
  int? maxLen,
}) {
  final button = kind == 'checkbox' || kind == 'radio';
  return FormFieldDto(
    name: name,
    kind: kind,
    textValue: kind == 'text' ? '' : null,
    checked: button ? false : null,
    selected: const [],
    options: switch (kind) {
      'radio' || 'combo' || 'list' => _options,
      _ => const [],
    },
    readOnly: readOnly,
    required_: required,
    multiline: false,
    password: false,
    comb: false,
    maxLen: maxLen,
    multiSelect: multiSelect,
    edit: false,
    widgets: [
      FormWidgetDto(
        page: page,
        rect: Float32List.fromList(
          small ? [45, top - 8, 53, top] : [45, top - 32, 140, top],
        ),
      ),
      if (kind == 'radio')
        FormWidgetDto(
          page: page,
          rect: Float32List.fromList([210, top - 32, 305, top]),
        ),
    ],
  );
}

class _Store implements FormStore {
  _Store(List<FormFieldDto> fields)
    : values = {for (final field in fields) field.name: field};

  final Map<String, FormFieldDto> values;
  final saved = <String?>[];

  @override
  Future<List<FormFieldDto>> fields() async => values.values.toList();

  void _write(
    String name, {
    String? text,
    bool? checked,
    List<String>? selected,
  }) {
    final old = values[name]!;
    values[name] = FormFieldDto(
      name: name,
      kind: old.kind,
      textValue: text ?? old.textValue,
      checked: checked ?? old.checked,
      selected: selected ?? old.selected,
      options: old.options,
      readOnly: old.readOnly,
      required_: old.required_,
      multiline: old.multiline,
      password: old.password,
      comb: old.comb,
      maxLen: old.maxLen,
      multiSelect: old.multiSelect,
      edit: old.edit,
      widgets: old.widgets,
    );
  }

  @override
  Future<void> setText(String name, String value) async =>
      _write(name, text: value);

  @override
  Future<void> setChecked(String name, bool value) async =>
      _write(name, checked: value);

  @override
  Future<void> setRadio(String name, String exportValue) async =>
      _write(name, checked: true, selected: [exportValue]);

  @override
  Future<void> setChoice(String name, List<String> values) async =>
      _write(name, selected: values);
}

Finder _highlight(String name) =>
    find.bySemanticsLabel(RegExp('^${RegExp.escape(name)}、'));

Finder _icon(String tooltip) => find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == tooltip,
);

Future<void> _frames(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 400));
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.tap(finder);
  await _frames(tester);
}

Future<_Store> _mount(
  WidgetTester tester,
  List<FormFieldDto> fields, {
  int pageCount = 1,
}) async {
  // testWidgets は既定で semanticsEnabled: true。ensureSemantics の handle は
  // addTearDown より前に終了検査が走るため使わない。
  final store = _Store(fields);
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<String>(
                builder: (context) => FormsPage<String>(
                  title: '例.pdf',
                  initialPage: 0,
                  pages: List.filled(
                    pageCount,
                    const PageGeometry(
                      cropBox: RectDto(x1: 0, y1: 0, x2: 400, y2: 400),
                      rotation: 0,
                    ),
                  ),
                  initialFields: fields,
                  preview: (page) => ColoredBox(
                    key: ValueKey('preview-$page'),
                    color: Colors.white,
                  ),
                  store: store,
                  canOverwrite: true,
                  save: (name) async {
                    store.saved.add(name);
                    return 'saved';
                  },
                ),
              ),
            ),
            child: const Text('フォームを開く'),
          ),
        ),
      ),
    ),
  );
  await _tap(tester, find.text('フォームを開く'));
  return store;
}

void main() {
  test('MaxLen counts Unicode scalar values like the PDF core', () {
    expect(pdfTextLength('abc'), 3);
    expect(pdfTextLength('𠮷'), 1);
    expect(pdfTextLength('e\u0301'), 2);
    expect(truncatePdfText('ab𠮷c', 3), 'ab𠮷');
    expect(truncatePdfText('ae\u0301', 2), 'a');
  });

  testWidgets('text draft is committed before overwrite', (tester) async {
    final store = await _mount(tester, [_field('名前', 'text')]);
    await _tap(tester, _highlight('名前'));
    await tester.enterText(find.byType(TextField), '日本語');
    await _tap(tester, _icon('上書き保存'));
    expect(store.values['名前']?.textValue, '日本語');
    expect(find.text('元の PDF を上書きしますか？'), findsOneWidget);
    expect(store.saved, isEmpty);
    await _tap(tester, find.widgetWithText(TextButton, 'キャンセル'));
    expect(store.saved, isEmpty);
    await _tap(tester, _icon('上書き保存'));
    await _tap(tester, find.widgetWithText(FilledButton, '上書き保存'));
    expect(store.saved, [null]);
  }, timeout: _timeout);

  testWidgets(
    'small checkboxes toggle and the tapped radio option is selected',
    (tester) async {
      final store = await _mount(tester, [
        _field('同意', 'checkbox', small: true),
        _field('連絡方法', 'radio', top: 265),
      ]);
      final hit = tester.getRect(_highlight('同意'));
      expect(hit.width, greaterThanOrEqualTo(48));
      expect(hit.height, greaterThanOrEqualTo(48));
      await tester.tapAt(hit.center + const Offset(18, 0));
      await _frames(tester);
      expect(store.values['同意']?.checked, true);
      await _tap(tester, _highlight('同意'));
      expect(store.values['同意']?.checked, false);
      await _tap(tester, _highlight('連絡方法').last);
      expect(store.values['連絡方法']?.selected, ['b']);
      await _tap(tester, _highlight('連絡方法').first);
      expect(store.values['連絡方法']?.selected, ['a']);
    },
    timeout: _timeout,
  );

  testWidgets('combo and multi-select list store export values', (
    tester,
  ) async {
    final store = await _mount(tester, [
      _field('都道府県', 'combo'),
      _field('地域', 'list', top: 265, multiSelect: true),
    ]);
    await _tap(tester, _highlight('都道府県'));
    await _tap(tester, find.text('Beta'));
    expect(store.values['都道府県']?.selected, ['b']);
    await _tap(tester, _highlight('地域'));
    await _tap(tester, find.text('Alpha'));
    await _tap(tester, find.text('Beta'));
    await _tap(tester, find.text('完了'));
    expect(store.values['地域']?.selected, ['a', 'b']);
  }, timeout: _timeout);

  testWidgets('read-only and unsupported widgets give distinct notices', (
    tester,
  ) async {
    await _mount(tester, [
      _field('固定', 'text', readOnly: true),
      _field('署名欄', 'signature', top: 265),
    ]);
    await _tap(tester, _highlight('固定'));
    expect(find.text('読み取り専用の欄です'), findsOneWidget);
    await _tap(tester, _highlight('署名欄'));
    await _frames(tester);
    expect(find.text('この種類の欄は未対応です'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
  }, timeout: _timeout);

  testWidgets('previous, next and Tab skip unavailable fields across pages', (
    tester,
  ) async {
    final store = await _mount(tester, [
      _field('最初', 'text'),
      _field('固定', 'text', readOnly: true, top: 265),
      _field('署名欄', 'signature', page: 1),
      _field('最後', 'text', page: 1, top: 265),
    ], pageCount: 2);
    await _tap(tester, _highlight('最初'));
    await tester.enterText(find.byType(TextField), '入力済み');
    await _tap(tester, find.text('次へ'));
    expect(store.values['最初']?.textValue, '入力済み');
    expect(find.byKey(const ValueKey('preview-1')), findsOneWidget);
    expect(find.text('最後'), findsOneWidget);
    await _tap(tester, find.text('前へ'));
    expect(find.byKey(const ValueKey('preview-0')), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await _frames(tester);
    expect(find.text('最後'), findsOneWidget);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await _frames(tester);
    expect(find.text('最初'), findsOneWidget);
  }, timeout: _timeout);

  testWidgets('required fields can be located or left empty', (tester) async {
    final store = await _mount(tester, [
      _field('住所', 'text', page: 1, required: true),
    ], pageCount: 2);
    await _tap(tester, _icon('上書き保存'));
    expect(find.text('未入力の必須欄'), findsOneWidget);
    await _tap(tester, find.text('住所'));
    expect(find.byKey(const ValueKey('preview-1')), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    await _tap(tester, _icon('上書き保存'));
    await _tap(tester, find.text('未入力のまま保存'));
    expect(store.saved, isEmpty);
    await _tap(tester, find.widgetWithText(FilledButton, '上書き保存'));
    expect(store.saved, [null]);
    expect(store.values['住所']?.textValue, isEmpty);
  }, timeout: _timeout);

  testWidgets('back confirms even when the change is still a draft', (
    tester,
  ) async {
    final store = await _mount(tester, [_field('名前', 'text')]);
    await _tap(tester, _highlight('名前'));
    await tester.enterText(find.byType(TextField), '未保存');
    await tester.pump();
    final scopes = tester.widgetList<PopScope<Object?>>(
      find.byType(PopScope<String>),
    );
    expect(scopes.map((scope) => scope.canPop).toList(), [
      false,
    ], reason: '未確定の入力があるときは戻る操作を止める');
    await _tap(tester, find.byType(BackButton));
    expect(find.text('変更を破棄しますか？'), findsOneWidget);
    await _tap(tester, find.text('キャンセル'));
    expect(find.text('未保存'), findsOneWidget);
    await _tap(tester, find.byType(BackButton));
    await _tap(tester, find.text('破棄'));
    expect(find.text('フォームを開く'), findsOneWidget);
    expect(store.values['名前']?.textValue, isEmpty);
    expect(store.saved, isEmpty);
  }, timeout: _timeout);

  testWidgets('MaxLen allows composing and limits committed scalar values', (
    tester,
  ) async {
    final store = await _mount(tester, [_field('短い欄', 'text', maxLen: 2)]);
    await _tap(tester, _highlight('短い欄'));
    final field = find.byType(TextField);
    await tester.showKeyboard(field);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: 'かなかな',
        selection: TextSelection.collapsed(offset: 4),
        composing: TextRange(start: 0, end: 4),
      ),
    );
    await tester.pump();
    expect(tester.widget<TextField>(field).controller?.text, 'かなかな');
    await _tap(tester, find.text('完了'));
    expect(find.text('文字変換を確定してください。'), findsOneWidget);
    expect(store.values['短い欄']?.textValue, isEmpty);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '𠮷あい',
        selection: TextSelection.collapsed(offset: 4),
      ),
    );
    await tester.pump();
    // MaxLen は F1 のコアと同じく Unicode スカラー値で数える（𠮷 は 1）。
    expect(tester.widget<TextField>(field).controller?.text, '𠮷あ');
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '👩‍👩‍👧‍👦',
        selection: TextSelection.collapsed(offset: 11),
      ),
    );
    await tester.pump();
    // 7 スカラー値の書記素は途中で切らずに入れない。
    expect(tester.widget<TextField>(field).controller?.text, isEmpty);
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(
        text: '𠮷あ',
        selection: TextSelection.collapsed(offset: 3),
      ),
    );
    await tester.pump();
    await _tap(tester, find.text('完了'));
    expect(store.values['短い欄']?.textValue, '𠮷あ');
  }, timeout: _timeout);
}
