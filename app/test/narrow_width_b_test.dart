import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/annotations/annotation_flow.dart';
import 'package:pdf_no_app/annotations/annotation_geometry.dart';
import 'package:pdf_no_app/annotations/annotations_page.dart';
import 'package:pdf_no_app/editor/page_edit_dialogs.dart';
import 'package:pdf_no_app/editor/page_organizer.dart';
import 'package:pdf_no_app/editor/pdf_processing_dialogs.dart';
import 'package:pdf_no_app/editor/pdf_save_options.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/signature/signature.dart';
import 'package:pdf_no_app/signature/signature_store.dart';
import 'package:pdf_no_app/src/rust/api/annotation_api.dart';

const _narrowSize = Size(320, 480);
const _timeout = Timeout(Duration(seconds: 60));

void _setViewport(WidgetTester tester) {
  tester.view.physicalSize = _narrowSize;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Widget _wrapApp(Widget home, {List<NavigatorObserver> observers = const []}) =>
    MaterialApp(
      locale: Locale('ja'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      navigatorObservers: observers,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: TextScaler.linear(1.3)),
        child: child!,
      ),
      home: home,
    );

Future<void> _pumpFrames(WidgetTester tester) async {
  await tester.pump();
  expect(tester.takeException(), isNull);
  await tester.pump(const Duration(milliseconds: 300));
  expect(tester.takeException(), isNull);
  await tester.pump();
  expect(tester.takeException(), isNull);
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  expect(finder, findsOneWidget);
  await tester.ensureVisible(finder);
  await _pumpFrames(tester);
  await tester.tap(finder);
  await _pumpFrames(tester);
}

Finder _dialogText(String text) =>
    find.descendant(of: find.byType(AlertDialog), matching: find.text(text));

Finder _iconButton(String tooltip) => find.byWidgetPredicate(
  (widget) => widget is IconButton && widget.tooltip == tooltip,
);

void main() {
  testWidgets('annotation flow warnings fit at 320x480 with textScaler 1.3', (
    tester,
  ) async {
    _setViewport(tester);
    final directory = Directory.systemTemp.createTempSync('narrow-annotation-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final pendingFile = File(
      '${directory.path}${Platform.pathSeparator}pending.pdf',
    )..writeAsBytesSync(const <int>[]);
    final signedFile = File(
      '${directory.path}${Platform.pathSeparator}signed.pdf',
    )..writeAsBytesSync(const [1, 2, 3]);
    final access = FakeFileAccess()
      ..files[pendingFile.path] = Uint8List(0)
      ..files[signedFile.path] = Uint8List.fromList(const [1, 2, 3])
      ..pendingWriteBackReviews.add(pendingFile.uri.toString());
    final observer = _DialogObserver();
    late BuildContext context;

    await tester.pumpWidget(
      _wrapApp(
        Builder(
          builder: (value) {
            context = value;
            return const Scaffold();
          },
        ),
        observers: [observer],
      ),
    );
    await _pumpFrames(tester);

    late Future<AnnotationEditResult?> pendingResult;
    await tester.runAsync(() async {
      // The dialog signal must complete in the same real zone that awaits it
      // (same as page_edit_safeguards_test); created outside, it never fires.
      observer.watchNextDialog();
      pendingResult = editAnnotations(
        context,
        title: 'pending.pdf',
        documentKey: pendingFile.uri.toString(),
        access: access,
        settings: InMemorySettingsStore(),
        initialPage: 0,
      );
      await Future.any<void>([
        observer.nextDialog.future,
        pendingResult.then<void>((_) {}),
      ]);
    });
    await _pumpFrames(tester);
    expect(find.text('前回の保存が中断されました'), findsOneWidget);
    await _tap(tester, _dialogText('閉じる'));
    await tester.runAsync(() async {
      expect(await pendingResult, isNull);
    });

    late Future<AnnotationEditResult?> signedResult;
    await tester.runAsync(() async {
      // The dialog signal must complete in the same real zone that awaits it
      // (same as page_edit_safeguards_test); created outside, it never fires.
      observer.watchNextDialog();
      signedResult = editAnnotations(
        context,
        title: 'signed.pdf',
        documentKey: signedFile.uri.toString(),
        access: access,
        settings: InMemorySettingsStore(),
        initialPage: 0,
        temporaryDirectory: () async => directory,
        checkSignature: ({required String path}) async {
          expect(File(path).existsSync(), isTrue);
          return true;
        },
      );
      await Future.any<void>([
        observer.nextDialog.future,
        signedResult.then<void>((_) {}),
      ]);
    });
    await _pumpFrames(tester);
    expect(find.text('電子署名付きの PDF です'), findsOneWidget);
    await _tap(tester, _dialogText('閉じる'));
    await tester.runAsync(() async {
      expect(await signedResult, isNull);
    });
  }, timeout: _timeout);

  testWidgets(
    'editor dialogs fit and remain operable at 320x480 with textScaler 1.3',
    (tester) async {
      _setViewport(tester);
      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => Scaffold(
              body: ListView(
                children: [
                  TextButton(
                    onPressed: () async {
                      await askSplitRanges(context, 20, const []);
                    },
                    child: const Text('OPEN split'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await askPageSize(context);
                    },
                    child: const Text('OPEN size'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await askPageCrop(
                        context,
                        const Size(210, 297),
                        const ColoredBox(color: Colors.white),
                      );
                    },
                    child: const Text('OPEN crop'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await askPageNumbers(context);
                    },
                    child: const Text('OPEN page numbers'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await askTextWatermark(context);
                    },
                    child: const Text('OPEN watermark'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await askPdfSaveOptions(context, '非常に長いファイル名のサンプル.pdf');
                    },
                    child: const Text('OPEN save options'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await askImposition(context, 120);
                    },
                    child: const Text('OPEN imposition'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await askCompression(context, 2 * 1024 * 1024);
                    },
                    child: const Text('OPEN compression'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await showCompressionResult(
                        context,
                        originalSize: 2048,
                        resultSize: 1024,
                        writable: true,
                      );
                    },
                    child: const Text('OPEN compression result'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await showImpositionResult(
                        context,
                        pages: 120,
                        excludedAnnotations: 8,
                        writable: true,
                      );
                    },
                    child: const Text('OPEN imposition result'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await confirmPageAction(
                        context,
                        '選択した全ページに同じ矩形を適用しますか？',
                        '適用',
                      );
                    },
                    child: const Text('OPEN confirmation'),
                  ),
                  TextButton(
                    onPressed: () async {
                      await askPdfName(context, '非常に長いファイル名のサンプル.pdf');
                    },
                    child: const Text('OPEN file name'),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester);

      await _tap(tester, find.text('OPEN split'));
      await tester.enterText(find.byType(TextFormField), '1-3');
      await _tap(tester, _dialogText('次へ'));

      await _tap(tester, find.text('OPEN size'));
      await _tap(tester, _dialogText('適用'));

      await _tap(tester, find.text('OPEN crop'));
      await _tap(tester, _dialogText('適用'));

      await _tap(tester, find.text('OPEN page numbers'));
      await _tap(tester, _dialogText('適用'));

      await _tap(tester, find.text('OPEN watermark'));
      await tester.enterText(
        find.byKey(const ValueKey('watermark-text')),
        '社外秘',
      );
      await _tap(tester, _dialogText('適用'));

      await _tap(tester, find.text('OPEN save options'));
      await _tap(tester, _dialogText('パスワードで保護'));
      await tester.ensureVisible(
        find.byKey(const ValueKey('protect-password')),
      );
      await _pumpFrames(tester);
      await tester.enterText(
        find.byKey(const ValueKey('protect-password')),
        'secure-pass-123',
      );
      await tester.ensureVisible(
        find.byKey(const ValueKey('protect-confirmation')),
      );
      await _pumpFrames(tester);
      await tester.enterText(
        find.byKey(const ValueKey('protect-confirmation')),
        'secure-pass-123',
      );
      await _tap(tester, _dialogText('保存'));

      await _tap(tester, find.text('OPEN imposition'));
      await _tap(tester, _dialogText('実行'));

      await _tap(tester, find.text('OPEN compression'));
      await _tap(tester, _dialogText('実行'));

      await _tap(tester, find.text('OPEN compression result'));
      await _tap(tester, _dialogText('別名で保存'));

      await _tap(tester, find.text('OPEN imposition result'));
      await _tap(tester, _dialogText('上書き保存'));

      await _tap(tester, find.text('OPEN confirmation'));
      await _tap(tester, _dialogText('適用'));

      await _tap(tester, find.text('OPEN file name'));
      await tester.enterText(find.byType(TextFormField), 'short-name');
      await _tap(tester, _dialogText('保存'));
    },
    timeout: _timeout,
  );

  testWidgets(
    'annotation dialogs and list sheet fit and remain operable at 320x480 with textScaler 1.3',
    (tester) async {
      _setViewport(tester);
      final store = _NarrowAnnotationStore();
      for (var index = 0; index < 18; index++) {
        final id = 'seed-$index';
        store.rows[id] = AnnotationDto(
          id: id,
          page: 0,
          rect: const RectDto(x1: 20, y1: 20, x2: 40, y2: 40),
          opacity: 1,
          contents: '長い注釈の内容を画面幅で折り返し、一覧をスクロールできることを確認するためのテキストです。',
          subtype: AnnotationSubtype.text,
          quadPoints: const [],
          strokes: const [],
          borderWidth: 0,
          fontSize: 0,
          icon: 'Note',
        );
      }
      final signatures = _NarrowSignatureStore();
      String? savedName;

      await tester.pumpWidget(
        _wrapApp(
          Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push<bool>(
                    MaterialPageRoute<bool>(
                      builder: (_) => AnnotationsPage<bool>(
                        title: 'とても長いファイル名のサンプルドキュメント.pdf',
                        initialPage: 0,
                        pages: const [
                          PageGeometry(
                            cropBox: RectDto(x1: 0, y1: 0, x2: 200, y2: 200),
                            rotation: 0,
                          ),
                        ],
                        preview: (_) => const ColoredBox(color: Colors.white),
                        store: store,
                        signatureStore: signatures,
                        canOverwrite: true,
                        save: (name) async {
                          savedName = name;
                          return true;
                        },
                      ),
                    ),
                  ),
                  child: const Text('OPEN annotations'),
                ),
              ),
            ),
          ),
        ),
      );
      await _pumpFrames(tester);
      await _tap(tester, find.text('OPEN annotations'));
      expect(find.byKey(const ValueKey('annotation-canvas')), findsOneWidget);

      await _tap(tester, _iconButton('注釈一覧'));
      expect(find.text('注釈一覧'), findsOneWidget);
      // 遅延構築された行が増えても、スクロールとタップで同じ最終行を指す。
      final lastDelete = find.byKey(
        const ValueKey('annotation-delete-seed-17'),
      );
      await tester.scrollUntilVisible(
        lastDelete,
        200,
        scrollable: find.descendant(
          of: find.byType(BottomSheet),
          matching: find.byType(Scrollable),
        ),
      );
      await _pumpFrames(tester);
      expect(lastDelete.hitTestable(), findsOneWidget);
      await tester.tap(lastDelete);
      await _pumpFrames(tester);
      expect(store.rows.containsKey('seed-17'), isFalse);

      await _tap(tester, _iconButton('付箋を追加'));
      final canvas = tester.getRect(
        find.byKey(const ValueKey('annotation-canvas')),
      );
      // キャンバス中央のタップでは CI で付箋ダイアログが開かなかった（run 48774745985）。
      // annotations_page_test の _addNote と同じ相対位置をタップする。
      await tester.tapAt(
        canvas.topLeft + Offset(canvas.width * .25, canvas.height * .30),
      );
      await _pumpFrames(tester);
      expect(find.byType(AlertDialog), findsOneWidget);
      await tester.enterText(find.byType(TextField), '確認事項');
      await _tap(tester, _dialogText('追加'));

      await _tap(tester, _iconButton('テキスト'));
      final textCanvas = tester.getRect(
        find.byKey(const ValueKey('annotation-canvas')),
      );
      await tester.tapAt(textCanvas.center);
      await _pumpFrames(tester);
      await tester.enterText(find.byType(TextField), '狭幅でのテスト');
      await tester.ensureVisible(_dialogText('追加'));
      await _tap(tester, _dialogText('追加'));
      expect(store.lastSimplifyInk, isFalse);

      await _tap(tester, find.byType(BackButton));
      expect(find.text('注釈の変更を破棄しますか？'), findsOneWidget);
      await _tap(tester, _dialogText('キャンセル'));

      await _tap(tester, _iconButton('署名'));
      await _tap(tester, find.text('署名 1 · 紺'));
      expect(find.text('手書き署名について'), findsOneWidget);
      await _tap(tester, _dialogText('確認'));

      await _tap(tester, _iconButton('別名で保存'));
      await tester.enterText(find.byType(TextFormField), 'saved-copy');
      await _tap(tester, _dialogText('保存'));
      expect(savedName, 'saved-copy');
    },
    timeout: _timeout,
  );
}

class _DialogObserver extends NavigatorObserver {
  late Completer<void> nextDialog;

  void watchNextDialog() {
    nextDialog = Completer<void>();
  }

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    if (route is PopupRoute<dynamic>) {
      final pending = nextDialog;
      if (!pending.isCompleted) {
        pending.complete();
      }
    }
  }
}

class _NarrowAnnotationStore implements AnnotationStore {
  final rows = <String, AnnotationDto>{};
  bool? lastSimplifyInk;
  var _nextId = 0;

  @override
  Future<List<AnnotationDto>> listPage(int page) async =>
      rows.values.where((item) => item.page == page).toList();

  @override
  Future<String> add(
    AnnotationDto annotation, {
    bool simplifyInk = false,
  }) async {
    lastSimplifyInk = simplifyInk;
    final id = 'added-${_nextId++}';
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
    );
    return id;
  }

  @override
  Future<void> update(AnnotationDto annotation) async {
    rows[annotation.id] = annotation;
  }

  @override
  Future<void> delete(int page, String id) async {
    if (rows[id]?.page == page) {
      rows.remove(id);
    }
  }

  @override
  Future<bool> undo() async => false;

  @override
  Future<bool> redo() async => false;

  @override
  Future<bool> canUndo() async => false;

  @override
  Future<bool> canRedo() async => false;
}

class _NarrowSignatureStore extends SignatureStore {
  _NarrowSignatureStore() : super(() async => throw StateError('Unused'));

  @override
  Future<SignatureLibrary> load() async => SignatureLibrary(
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
  Future<void> markExplanationSeen() async {}
}
