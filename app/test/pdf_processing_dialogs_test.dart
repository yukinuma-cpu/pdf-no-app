import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:flutter_rust_bridge/flutter_rust_bridge.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/editor/pdf_action_messages.dart';
import 'package:pdf_no_app/editor/pdf_processing_dialogs.dart';
import 'package:pdf_no_app/l10n/app_localizations_ja.dart';
import 'package:pdf_no_app/src/rust/api/compress_api.dart';

Future<void> _open(
  WidgetTester tester,
  Future<void> Function(BuildContext) show, {
  Size size = const Size(320, 480),
}) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  await tester.pumpWidget(
    MaterialApp(
      locale: Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => show(context),
            child: const Text('開く'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('開く'));
  await tester.pumpAndSettle();
}

Future<void> _choose(WidgetTester tester, String from, String to) async {
  await tester.ensureVisible(find.text(from));
  await tester.pumpAndSettle();
  await tester.tap(find.text(from).hitTestable());
  await tester.pumpAndSettle();
  await tester.tap(find.text(to).last);
  await tester.pumpAndSettle();
}

void main() {
  test('imposition content limit has a user-facing message', () {
    expect(
      pdfEditRestriction(
        AppLocalizationsJa(),
        AnyhowException('imposition_content_limit: limit'),
      ),
      contains('面付けできるページ内容の容量を超えました'),
    );
  });

  testWidgets('加工結果を閉じる前に破棄を確認する', (tester) async {
    await _open(tester, (context) async {
      await showImpositionResult(
        context,
        pages: 2,
        excludedAnnotations: 0,
        writable: true,
      );
    });
    await tester.tap(find.text('閉じる'));
    await tester.pumpAndSettle();
    expect(find.text('結果を破棄しますか？'), findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(find.text('ページ加工の結果'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('破棄'));
    await tester.pumpAndSettle();
    expect(find.text('ページ加工の結果'), findsNothing);
  });

  testWidgets('圧縮の実行前に必要容量と分割を案内する', (tester) async {
    await _open(tester, (context) async {
      await askCompression(context, 64 * 1024 * 1024);
    });
    expect(find.textContaining('作業用の空き容量'), findsOneWidget);
    expect(find.textContaining('分割してから'), findsOneWidget);
  });

  for (final (code, message) in [
    ('original_changed', '元の PDF が変更されました。別名で保存してください。'),
    ('read_only', '元の PDF に書き込めません。別名で保存してください。'),
  ]) {
    testWidgets('加工結果は $code の後も別名で保存できる', (tester) async {
      PdfOutputAction? action;
      await _open(tester, (context) async {
        action = await showImpositionResult(
          context,
          pages: 2,
          excludedAnnotations: 0,
          writable: true,
          writeBackMessage: pdfWriteBackMessage(AppLocalizationsJa(), code),
        );
      });
      expect(find.text(message), findsOneWidget);
      expect(find.text('処理後のページ数 2 ページ'), findsOneWidget);
      expect(find.text('上書き保存'), findsNothing);
      await tester.tap(find.text('別名で保存'));
      await tester.pumpAndSettle();
      expect(action, PdfOutputAction.saveAs);
    });
  }

  testWidgets('320dp で集約と冊子のページ数を表示し余白の入力を検証する', (tester) async {
    ImpositionSettings? settings;
    await _open(tester, (context) async {
      settings = await askImposition(context, 5);
    });
    expect(find.text('処理後のページ数 3 ページ'), findsOneWidget);
    await _choose(tester, 'ページ集約（N アップ）', '冊子（中綴じ）');
    expect(find.text('処理後のページ数 4 ページ'), findsOneWidget);
    await _choose(tester, '冊子（中綴じ）', '余白調整');
    expect(find.text('処理後のページ数 5 ページ'), findsOneWidget);

    final top = find.byKey(const ValueKey('上'));
    await tester.ensureVisible(top);
    await tester.enterText(top, 'NaN');
    await tester.tap(find.text('実行'));
    await tester.pumpAndSettle();
    expect(find.text('数値を入力してください。'), findsOneWidget);
    expect(settings, isNull);

    await tester.enterText(top, '-12.5');
    await tester.tap(find.text('実行'));
    await tester.pumpAndSettle();
    expect(settings?.margins, [-12.5, 0.0, 0.0, 0.0]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('320dp で元サイズを表示し圧縮の画質を選べる', (tester) async {
    CompressionSettings? settings;
    await _open(tester, (context) async {
      settings = await askCompression(context, 1000);
    });
    expect(find.text('元のサイズ 1000 B'), findsOneWidget);
    await _choose(tester, '画質そのまま（可逆）', '画像を圧縮（非可逆）');
    await _choose(tester, '標準', '小さめ');
    await tester.tap(find.text('実行'));
    await tester.pumpAndSettle();
    expect(settings?.preset, CompressionPreset.small);
    expect(tester.takeException(), isNull);
  });

  for (final size in [const Size(320, 480), const Size(1024, 768)]) {
    testWidgets('${size.width}dp で削減率と保存操作を表示する', (tester) async {
      PdfOutputAction? action;
      await _open(tester, (context) async {
        action = await showCompressionResult(
          context,
          originalSize: 1000,
          resultSize: 750,
          writable: true,
        );
      }, size: size);
      expect(find.text('元のサイズ 1000 B'), findsOneWidget);
      expect(find.text('結果のサイズ 750 B'), findsOneWidget);
      expect(find.text('削減率 25.0%'), findsOneWidget);
      expect(find.text('上書き保存'), findsOneWidget);
      await tester.tap(find.text('別名で保存'));
      await tester.pumpAndSettle();
      expect(action, PdfOutputAction.saveAs);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('サイズが減らなければ保存操作を表示しない', (tester) async {
    await _open(tester, (context) async {
      await showCompressionResult(
        context,
        originalSize: 1000,
        resultSize: 1000,
        writable: true,
      );
    });
    expect(find.text('結果のサイズ 1000 B'), findsOneWidget);
    expect(find.text('削減率 0.0%'), findsOneWidget);
    expect(find.textContaining('保存しません'), findsOneWidget);
    expect(find.text('上書き保存'), findsNothing);
    expect(find.text('別名で保存'), findsNothing);
    await tester.tap(find.text('閉じる'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
