// #147: 壊れた PDF を開いてもアプリが落ちず、エラー表示か修復した表示になることを確かめる。
// Rust コア側の網羅的な試験は core/crates/robustness にある。ここでは閲覧画面
// （pdfrx と Rust の読み方向判定）を通る代表的な壊れ方だけを試す。
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';
import 'package:pdf_no_app/ui/app.dart';

import 'acceptance_support.dart';

List<int> _validPdf() {
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R >>',
    '<< /Type /Pages /Kids [3 0 R] /Count 1 >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 4 0 R >>',
    '<< /Length 17 >>\nstream\n0 0 m 300 400 l S\nendstream',
  ];
  final pdf = StringBuffer('%PDF-1.4\n');
  final offsets = <int>[];
  for (var i = 0; i < objects.length; i++) {
    offsets.add(pdf.length);
    pdf.write('${i + 1} 0 obj\n${objects[i]}\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${offsets.length + 1}\n0000000000 65535 f \n');
  for (final offset in offsets) {
    pdf.write('${offset.toString().padLeft(10, '0')} 00000 n \n');
  }
  pdf.write(
    'trailer\n<< /Size ${offsets.length + 1} /Root 1 0 R >>\n'
    'startxref\n$xref\n%%EOF\n',
  );
  return ascii.encode(pdf.toString());
}

/// 開けないはずの入力。エラー表示が出ることまで確かめる。
final _unreadable = <String, List<int>>{
  'empty': <int>[],
  'garbage': utf8.encode('これは PDF ではありません。\n' * 64),
  'header-only': ascii.encode('%PDF-1.7\n'),
};

/// 修復して開けることもある入力。エラー表示かページ表示のどちらかになればよい。
final _damaged = <String, List<int>>{
  'truncated-half': _validPdf().sublist(0, _validPdf().length ~/ 2),
  'no-trailer': _validPdf().sublist(
    0,
    ascii.decode(_validPdf()).indexOf('xref'),
  ),
  'wrong-startxref': ascii.encode(
    ascii
        .decode(_validPdf())
        .replaceFirst(RegExp(r'startxref\n\d+'), 'startxref\n999999'),
  ),
};

const _error = 'PDFを読み込めませんでした。';

Future<void> _open(WidgetTester tester, String name, List<int> content) async {
  final directory = await bounded(
    Directory.systemTemp.createTemp('malformed-pdf-'),
    'create fixture directory',
  );
  addTearDown(
    () => bounded(directory.delete(recursive: true), 'delete fixtures'),
  );
  final bytes = Uint8List.fromList(content);
  final file = File('${directory.path}/$name.pdf');
  await bounded(file.writeAsBytes(bytes), 'write $name.pdf');
  final access = FakeFileAccess()
    ..files[file.path] = bytes
    ..nextSelection = [
      PickedDocument(
        documentKey: file.uri.toString(),
        displayName: '$name.pdf',
      ),
    ];
  await bounded(
    tester.pumpWidget(
      PdfNoApp(
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: access,
          settings: InMemorySettingsStore(),
        ),
      ),
    ),
    'mount app',
  );
  final open = find
      .byWidgetPredicate(
        (widget) =>
            widget is FilledButton &&
            widget.key == const Key('open-files') &&
            widget.onPressed != null,
      )
      .hitTestable();
  await waitFor(tester, open);
  await tap(tester, open);
}

bool _showsPage(WidgetTester tester) => find
    .byWidgetPredicate(
      (widget) =>
          widget is Text && RegExp(r'^\d+ / \d+$').hasMatch(widget.data ?? ''),
    )
    .evaluate()
    .isNotEmpty;

Future<void> _unmount(WidgetTester tester) async {
  // 読み込み失敗の後もアプリが描画を続けられること。
  await tester.pump(const Duration(milliseconds: 500));
  expect(tester.takeException(), isNull);
  await bounded(tester.pumpWidget(const SizedBox.shrink()), 'unmount app');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => bounded(initRust(), 'Rust initialization'));

  for (final MapEntry(key: name, value: content) in _unreadable.entries) {
    testWidgets('shows an error for an unreadable PDF ($name)', (tester) async {
      await _open(tester, name, content);
      await waitFor(tester, find.text(_error));
      await _unmount(tester);
    }, timeout: const Timeout(Duration(seconds: 60)));
  }

  for (final MapEntry(key: name, value: content) in _damaged.entries) {
    testWidgets('opens or rejects a damaged PDF without crashing ($name)', (
      tester,
    ) async {
      await _open(tester, name, content);
      expect(
        await pumpUntil(
          tester,
          'error or first page for $name',
          () => find.text(_error).evaluate().isNotEmpty || _showsPage(tester),
        ),
        isTrue,
      );
      await _unmount(tester);
    }, timeout: const Timeout(Duration(seconds: 60)));
  }
}
