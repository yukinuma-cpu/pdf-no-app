import 'package:pdf_no_app/l10n/app_localizations.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/annotations/annotation_geometry.dart';
import 'package:pdf_no_app/signature/signature.dart';
import 'package:pdf_no_app/signature/signature_pad.dart';
import 'package:pdf_no_app/signature/signature_placement.dart';
import 'package:pdf_no_app/signature/signature_store.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';

Finder _icon(String tooltip) => find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == tooltip,
);

HandwrittenSignature _signature() => HandwrittenSignature(
  color: SignatureColor.navy,
  aspectRatio: 2,
  strokes: const [
    [SignaturePoint(0, 0, 0.25), SignaturePoint(1, 1, 0.75)],
  ],
);

class _UncheckedSignature implements HandwrittenSignature {
  _UncheckedSignature(this.strokes);

  @override
  final List<List<SignaturePoint>> strokes;

  @override
  double get aspectRatio => 2;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('保存後にバックアップ除外を呼び、除外失敗時も保存は成功する', () async {
    final dir = await Directory.systemTemp.createTemp('signature-backup-test-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}signatures.json');
    final savedContents = <String>[];
    final paths = <String>[];
    final store = SignatureStore(
      () async => file,
      excludeFromBackup: (path) async {
        paths.add(path);
        savedContents.add(await File(path).readAsString());
        throw StateError('backup exclusion failed');
      },
    );

    await store.add(_signature());
    await store.markExplanationSeen();

    expect(paths, [file.path, file.path]);
    expect(savedContents, hasLength(2));
    expect(jsonDecode(savedContents.first)['entries'], hasLength(1));
    expect(jsonDecode(savedContents.last)['explanationSeen'], isTrue);
    expect((await store.load()).explanationSeen, isTrue);
  });

  test('端末内ストアの往復、同時追加の上限、削除', () async {
    final dir = await Directory.systemTemp.createTemp('signature-test-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}signatures.json');
    final store = SignatureStore(() async => file);
    final signature = _signature();
    expect((await store.load()).entries, isEmpty);
    await Future.wait(List.generate(10, (_) => store.add(signature)));
    await expectLater(store.add(signature), throwsStateError);
    await store.markExplanationSeen();

    final reopened = SignatureStore(() async => file);
    final library = await reopened.load();
    expect(library.entries, hasLength(10));
    expect(library.entries.first.toJson(), signature.toJson());
    expect(library.explanationSeen, isTrue);
    await reopened.delete(library.entries.first);
    expect((await store.load()).entries, hasLength(9));
    expect(await File('${file.path}.tmp').exists(), isFalse);
  });

  for (final (name, bytes) in [
    ('不正な JSON', utf8.encode('{"version":1,')),
    ('未対応バージョン', utf8.encode('{"version":2,"entries":[]}')),
    ('不正な署名データ', utf8.encode('{"version":1,"entries":[{}]}')),
    ('不正な UTF-8', [0xff, 0xfe]),
    (
      'サイズ超過',
      [
        ...utf8.encode('{"version":1,"entries":[]}'),
        ...List.filled(SignatureStore.maxFileBytes, 32),
      ],
    ),
  ]) {
    test('$name をそのまま退避して一度だけ通知する', () async {
      final dir = await Directory.systemTemp.createTemp('signature-corrupt-');
      addTearDown(() => dir.delete(recursive: true));
      final sep = Platform.pathSeparator;
      final file = File('${dir.path}${sep}signatures.json');
      final backups = Directory('${dir.path}${sep}signatures_corrupt');
      final excluded = <String>[];
      final store = SignatureStore(
        () async => file,
        excludeFromBackup: (path) async {
          excluded.add(path);
        },
      );
      await file.writeAsBytes(bytes);
      final results = await Future.wait([store.load(), store.load()]);
      expect(results.first.loadFailed, isTrue);
      expect(results.last.loadFailed, isFalse);
      expect(results.first.entries, isEmpty);
      expect(await file.exists(), isFalse);
      final backup = (await backups.list().single) as File;
      expect(backup.path, matches(r'signatures\.corrupt-.*Z\.json$'));
      expect(await backup.readAsBytes(), bytes);
      expect(excluded, [backups.path]);

      await store.add(_signature());
      expect(
        (await store.load()).entries.single.toJson(),
        _signature().toJson(),
      );
      expect(await backup.readAsBytes(), bytes);
    });
  }

  test('add が読み込み失敗を検出した場合も次の load に通知する', () async {
    final dir = await Directory.systemTemp.createTemp('signature-add-');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}${Platform.pathSeparator}signatures.json');
    await file.writeAsString('invalid');
    final store = SignatureStore(() async => file);
    await store.add(_signature());
    final library = await store.load();
    expect(library.entries, hasLength(1));
    expect(library.loadFailed, isTrue);
    expect((await store.load()).loadFailed, isFalse);
  });

  test('モデルと add は空のストロークや不正な座標を拒否する', () async {
    final store = SignatureStore(
      () async => throw StateError('unexpected I/O'),
    );
    for (final strokes in <List<List<SignaturePoint>>>[
      [],
      [[]],
      [
        [const SignaturePoint(double.nan, 0, 0.5)],
      ],
      [
        [const SignaturePoint(0, double.infinity, 0.5)],
      ],
      [
        [const SignaturePoint(0, 1.01, 0.5)],
      ],
      [
        [const SignaturePoint(-0.01, 0, 0.5)],
      ],
      [
        [const SignaturePoint(0, 0, double.negativeInfinity)],
      ],
    ]) {
      expect(
        () => HandwrittenSignature(
          color: SignatureColor.navy,
          aspectRatio: 2,
          strokes: strokes,
        ),
        throwsArgumentError,
      );
      await expectLater(
        store.add(_UncheckedSignature(strokes)),
        throwsArgumentError,
      );
    }
  });

  testWidgets('署名パッドは描画したときだけ戻る前に破棄を確認する', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push<HandwrittenSignature>(
              MaterialPageRoute(builder: (_) => const SignaturePad()),
            ),
            child: const Text('署名パッドを開く'),
          ),
        ),
      ),
    );
    final open = find.text('署名パッドを開く');
    final title = find.text('署名を作成');
    final confirm = find.text('署名を破棄しますか？');
    await tester.tap(open);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('戻る'));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(confirm, findsNothing);

    await tester.tap(open);
    await tester.pumpAndSettle();
    await tester.drag(
      find.byKey(const ValueKey('signature-pad')),
      const Offset(40, 20),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('戻る'));
    await tester.pumpAndSettle();
    expect(confirm, findsOneWidget);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(title, findsOneWidget);
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'プレビュー'))
          .onPressed,
      isNotNull,
    );

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(confirm, findsOneWidget);
    await tester.tap(find.text('破棄'));
    await tester.pumpAndSettle();
    expect(title, findsNothing);
    expect(open, findsOneWidget);
  });

  testWidgets('署名パッドでペンと指の記録、消去、やり直し、プレビュー', (tester) async {
    HandwrittenSignature? result;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () async {
                result = await Navigator.of(context).push<HandwrittenSignature>(
                  MaterialPageRoute(builder: (_) => const SignaturePad()),
                );
              },
              child: const Text('パッドを開く'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('パッドを開く'));
    await tester.pumpAndSettle();
    final pad = find.byKey(const ValueKey('signature-pad'));
    final center = tester.getCenter(pad);
    await tester.dragFrom(center, const Offset(50, 35));
    await tester.pump();
    await tester.tap(_icon('署名を消去'));
    await tester.pump();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'プレビュー'))
          .onPressed,
      isNull,
    );

    await tester.dragFrom(
      center,
      const Offset(40, 20),
      kind: PointerDeviceKind.stylus,
    );
    await tester.dragFrom(center, const Offset(-40, -20));
    await tester.pump();
    await tester.tap(_icon('ストロークを元に戻す'));
    await tester.pump();
    await tester.tap(_icon('ストロークをやり直す'));
    await tester.pump();
    await tester.tap(find.text('プレビュー'));
    await tester.pumpAndSettle();
    expect(find.text('署名プレビュー'), findsOneWidget);
    await tester.tap(find.text('署名を保存'));
    await tester.pumpAndSettle();
    expect(result!.strokes, hasLength(2));
    expect(result!.strokes.first.length, greaterThan(1));
    expect(result!.strokes.last.length, greaterThan(1));
    for (final point in result!.strokes.expand((stroke) => stroke)) {
      expect(point.x, inInclusiveRange(0, 1));
      expect(point.y, inInclusiveRange(0, 1));
    }
  }, timeout: const Timeout(Duration(seconds: 60)));

  for (final (rotation, moveX, resizedWidth, x, y) in [
    (90, 10.0, 162.0, 147.0, 258.0),
    // The 200 pt page has only 8 pt to the right of the initial rectangle.
    (180, 8.0, 144.0, 244.0, 247.0),
    (270, 10.0, 162.0, 253.0, 442.0),
  ]) {
    test('CropBox 原点ずれと回転 $rotation 度で署名 Ink に変換', () {
      final geometry = PageGeometry(
        cropBox: const RectDto(x1: 100, y1: 200, x2: 300, y2: 500),
        rotation: rotation,
      );
      final placement = SignaturePlacement(_signature());
      final rect = placement.initiallyAt(
        const Offset(120, 80),
        geometry.displaySize,
      );
      final moved = placement.move(
        rect,
        const Offset(10, 3),
        geometry.displaySize,
      );
      final resized = placement.resize(
        moved,
        2,
        const Offset(18, 9),
        geometry.displaySize,
      );
      expect(moved.topLeft - rect.topLeft, Offset(moveX, 3));
      expect(resized.topLeft, moved.topLeft);
      expect(resized.width, resized.height * 2);
      expect(resized.width, resizedWidth);
      final ink = placement.toAnnotation(resized, geometry, 3);
      expect(ink.subtype, AnnotationSubtype.ink);
      expect(ink.contents, '手書き署名');
      expect(ink.author, '');
      expect(ink.id, isEmpty);
      expect(ink.page, 3);
      expect(ink.strokes.single.first.x, closeTo(x, 0.001));
      expect(ink.strokes.single.first.y, closeTo(y, 0.001));
    });
  }
}
