import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/conversion/image_pdf_page.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/file_access.dart';

void main() {
  const channel = MethodChannel('pdfnoapp/file_access');
  final messenger =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> openSources(
    WidgetTester tester,
    ImagePdfBuilder build, {
    Locale locale = const Locale('ja'),
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => pickAndCreateImagePdf(
                context,
                const FileAccess(),
                build: build,
              ),
              child: const Text('画像から PDF を作成'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('画像から PDF を作成'));
    await tester.pumpAndSettle();
  }

  Future<PickedDocument?> unexpectedBuild(
    List<PickedImage> images,
    Uint8List turns,
    ImagePdfOptions options,
    bool Function() cancelled,
    ValueChanged<int> progress,
  ) async => throw StateError('PDF 作成が呼ばれました');

  Future<void> scan(WidgetTester tester) async {
    await tester.tap(find.text('スキャン'));
    await tester.pumpAndSettle();
  }

  testWidgets('画像の選択とスキャンを表示し、入口を閉じてもチャネルを呼ばない', (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return null;
    });
    await openSources(tester, unexpectedBuild);
    expect(find.text('画像を選択'), findsOneWidget);
    expect(find.text('スキャン'), findsOneWidget);
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(find.text('スキャン'), findsNothing);
    expect(calls, isEmpty);
  });

  for (final (code, message) in [
    ('cancelled', 'スキャンをキャンセルしました。'),
    ('scan_start_failed', 'スキャン機能を準備できませんでした。通信状況を確認して再試行してください。'),
  ]) {
    testWidgets('スキャン結果が $code のとき案内して PDF 作成へ進まない', (tester) async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'scanImages');
        throw PlatformException(code: code, message: message);
      });
      await openSources(tester, unexpectedBuild);
      await scan(tester);
      expect(find.text(message), findsOneWidget);
      expect(find.byType(ImagePdfPage), findsNothing);
    });
  }

  testWidgets('English scan errors use the platform code', (tester) async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'scanImages');
      throw PlatformException(code: 'image_too_large', message: '画像が大きすぎます。');
    });
    await openSources(tester, unexpectedBuild, locale: const Locale('en'));
    await tester.tap(find.text('Scan'));
    await tester.pumpAndSettle();
    expect(
      find.text('The images are too large. Use smaller or fewer images.'),
      findsOneWidget,
    );
    expect(find.text('画像が大きすぎます。'), findsNothing);
    expect(find.byType(ImagePdfPage), findsNothing);
  });

  testWidgets('カメラ権限の拒否を案内し、設定を開く', (tester) async {
    final calls = <String>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      if (call.method == 'scanImages') {
        throw PlatformException(code: 'scan_permission');
      }
      return null;
    });
    await openSources(tester, unexpectedBuild);
    await scan(tester);
    expect(find.textContaining('カメラへのアクセスを許可'), findsOneWidget);
    await tester.tap(find.text('設定を開く'));
    await tester.pumpAndSettle();
    expect(calls, ['scanImages', 'openCameraSettings']);
    expect(find.byType(ImagePdfPage), findsNothing);
  });

  testWidgets('スキャンした JPEG をページ順に既存の PDF 作成処理へ渡す', (tester) async {
    final pages = [
      Uint8List.fromList([0xff, 0xd8, 1]),
      Uint8List.fromList([0xff, 0xd8, 2]),
    ];
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'scanImages');
      return [
        for (var index = 0; index < pages.length; index++)
          {'displayName': 'スキャン ${index + 1}.jpg', 'bytes': pages[index]},
      ];
    });
    List<PickedImage>? received;
    await openSources(tester, (
      images,
      turns,
      options,
      cancelled,
      progress,
    ) async {
      received = images;
      return const PickedDocument(
        documentKey: 'file:///scan.pdf',
        displayName: 'scan.pdf',
      );
    });
    await scan(tester);
    expect(find.byType(ImagePdfPage), findsOneWidget);
    expect(received, isNull);
    await tester.tap(find.text('作成'));
    await tester.pumpAndSettle();
    expect(received!.map((image) => image.displayName), [
      'スキャン 1.jpg',
      'スキャン 2.jpg',
    ]);
    expect(received!.map((image) => image.bytes), pages);
    expect(find.byType(ImagePdfPage), findsNothing);
  });
}
