import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/editor/page_edit_files.dart';
import 'package:pdf_no_app/editor/page_edit_flow.dart';
import 'package:pdf_no_app/editor/page_history.dart';
import 'package:pdf_no_app/editor/page_organizer.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';

class _TrackingFileAccess extends FakeFileAccess {
  int readCalls = 0;
  int writeBackCalls = 0;
  bool allowWrite = true;

  @override
  Future<bool> canWrite(String documentKey) async =>
      allowWrite && await super.canWrite(documentKey);

  @override
  Future<OpenedDocument> openForRead(String documentKey) {
    readCalls++;
    return super.openForRead(documentKey);
  }

  @override
  Future<void> writeBack(
    String documentKey,
    String sourcePath, {
    String? expectedOriginal,
  }) async {
    writeBackCalls++;
    await super.writeBack(
      documentKey,
      sourcePath,
      expectedOriginal: expectedOriginal,
    );
  }
}

class _DialogObserver extends NavigatorObserver {
  Completer<void>? pushed;

  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    final dialog = pushed;
    if (route is PopupRoute<dynamic> && dialog != null && !dialog.isCompleted) {
      dialog.complete();
    }
  }
}

void main() {
  for (final writable in [true, false]) {
    testWidgets('pending recovery blocks the organizer (writable: $writable)', (
      tester,
    ) async {
      final file = File('original.pdf').absolute;
      final key = file.uri.toString();
      final access = _TrackingFileAccess()
        ..allowWrite = writable
        ..files[file.path] = Uint8List(0)
        ..pendingWriteBackReviews.add(key);
      late BuildContext context;
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Builder(
            builder: (value) {
              context = value;
              return const Scaffold();
            },
          ),
        ),
      );

      final result = organizePdf(
        context,
        title: 'original.pdf',
        documentKey: key,
        access: access,
      );
      await tester.pumpAndSettle();
      expect(find.text('前回の保存が中断されました'), findsOneWidget);
      expect(find.text('バックアップを書き出す'), findsOneWidget);
      expect(find.byType(PageOrganizer), findsNothing);
      expect(access.readCalls, 0);
      await tester.tap(find.text('閉じる'));
      await tester.pumpAndSettle();
      expect(await result, isNull);
    }, timeout: const Timeout(Duration(seconds: 60)));
  }

  testWidgets('signed PDFs cannot proceed to the organizer', (tester) async {
    final directory = Directory.systemTemp.createTempSync('page-edit-test-');
    addTearDown(() => directory.deleteSync(recursive: true));
    final file = File.fromUri(directory.uri.resolve('original.pdf'));
    final bytes = Uint8List.fromList([1, 2, 3]);
    file.writeAsBytesSync(bytes);
    final access = _TrackingFileAccess()..files[file.path] = bytes;
    final observer = _DialogObserver();
    late BuildContext context;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        navigatorObservers: [observer],
        home: Builder(
          builder: (value) {
            context = value;
            return const Scaffold();
          },
        ),
      ),
    );

    late Future<OrganizerResult?> result;
    String? copiedPath;
    await tester.runAsync(() async {
      // The dialog signal must complete in the same real zone as the copy.
      final dialog = observer.pushed = Completer<void>();
      result = organizePdf(
        context,
        title: 'original.pdf',
        documentKey: file.uri.toString(),
        access: access,
        temporaryDirectory: () async => directory,
        checkSignature: ({required String path}) async {
          copiedPath = path;
          return true;
        },
      );
      await Future.any<void>([dialog.future, result.then<void>((_) {})]);
    });
    await tester.pumpAndSettle();
    expect(find.text('電子署名付きの PDF です'), findsOneWidget);
    expect(find.text('電子署名付きの PDF は編集できません。'), findsOneWidget);
    expect(find.text('続ける'), findsNothing);
    expect(File(copiedPath!).readAsBytesSync(), bytes);
    await tester.tap(find.text('閉じる'));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      expect(await result, isNull);
    });
    expect(find.byType(PageOrganizer), findsNothing);
    expect(access.openHandles, isEmpty);
    expect(File(copiedPath!).existsSync(), isFalse);
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('failed validation shows a snackbar and skips writeBack', (
    tester,
  ) async {
    final file = File('original.pdf').absolute;
    final bytes = Uint8List.fromList([1, 2, 3]);
    const output = 'edited.pdf';
    final access = _TrackingFileAccess()
      ..files[file.path] = bytes
      ..files['original-copy.pdf'] = Uint8List.fromList(bytes)
      ..files[output] = Uint8List.fromList([4, 5, 6]);
    final history = PageHistory(1)..insertBlank();
    var validationCalls = 0;
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PageOrganizer(
          title: 'original.pdf',
          history: history,
          thumbnail: (_) => const SizedBox.shrink(),
          onSaveAs: (_) async {},
          onExtract: (_, _) async {},
          onOverwrite: () => writeBackVerifiedPdf(
            access,
            file.uri.toString(),
            output,
            expectedOriginal: 'original-copy.pdf',
            pageCount: history.pages.length,
            validate: (path, pageCount) async {
              validationCalls++;
              expect(path, output);
              expect(pageCount, 2);
              return false;
            },
          ),
        ),
      ),
    );
    await tester.tap(find.byTooltip('保存'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('上書き保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('元の PDF を上書きしますか？'), findsOneWidget);
    expect(find.text('パスワードで保護'), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, '上書き保存'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('保存用の PDF を確認できなかったため保存を中止しました。'), findsOneWidget);
    expect(validationCalls, 1);
    expect(access.writeBackCalls, 0);
    expect(access.files[file.path], [1, 2, 3]);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
