import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/documents/workspace_documents.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/home_layout.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/ui/app.dart';
import 'package:pdf_no_app/ui/workspace_view.dart';
import 'package:pdf_no_app/workspace/workspace.dart';

void main() {
  test(
    'document binding overrides PDF metadata and the display default',
    () async {
      final settings = InMemorySettingsStore();
      const key = 'content://documents/first';
      String? pdfDirection = 'r2l';
      var reads = 0;
      Future<BindingDirection> direction(BindingDirection fallback) async =>
          await readDocumentBindingDirection(
            settings: settings,
            documentKey: key,
            path: Future.value('/cache/first.pdf'),
            readPdfDirection: ({required path}) async {
              expect(path, '/cache/first.pdf');
              reads++;
              return pdfDirection;
            },
          ) ??
          fallback;

      expect(
        await direction(BindingDirection.leftToRight),
        BindingDirection.rightToLeft,
      );
      pdfDirection = 'l2r';
      expect(
        await direction(BindingDirection.rightToLeft),
        BindingDirection.rightToLeft,
      );
      pdfDirection = null;
      expect(
        await direction(BindingDirection.leftToRight),
        BindingDirection.leftToRight,
      );
      await settings.saveDocumentBindingDirection(
        key,
        BindingDirection.leftToRight,
      );
      pdfDirection = 'r2l';
      expect(
        await direction(BindingDirection.rightToLeft),
        BindingDirection.leftToRight,
      );
      expect(reads, 3);
    },
  );

  test(
    'document binding writes survive reopening and concurrent changes',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'document-binding',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/home_layout.json');
      final settings = JsonSettingsStore(file);
      await Future.wait([
        settings.saveDocumentBindingDirection(
          'first',
          BindingDirection.rightToLeft,
        ),
        settings.saveDocumentBindingDirection(
          'second',
          BindingDirection.rightToLeft,
        ),
        settings.saveDocumentBindingDirection(
          'first',
          BindingDirection.leftToRight,
        ),
      ]);
      final restarted = JsonSettingsStore(file);
      expect(
        await restarted.loadDocumentBindingDirection('first'),
        BindingDirection.leftToRight,
      );
      expect(
        await restarted.loadDocumentBindingDirection('second'),
        BindingDirection.rightToLeft,
      );
      expect(await restarted.loadDocumentBindingDirection('third'), isNull);
      expect(
        (await restarted.loadDisplaySettings()).bindingDirection,
        BindingDirection.leftToRight,
      );
    },
  );

  test(
    'display settings survive a new store and preserve legacy layout',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'display-settings',
      );
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/home_layout.json');
      final settings = JsonSettingsStore(file);
      await settings.saveHomeLayout(HomeLayout.defaults);
      await settings.saveDisplaySettings(
        const DisplaySettings(
          theme: AppTheme.dark,
          invertPages: true,
          pageLayout: PageLayoutMode.spreadCover,
          bindingDirection: BindingDirection.rightToLeft,
        ),
      );
      final restarted = JsonSettingsStore(file);
      final display = await restarted.loadDisplaySettings();
      expect(display.theme, AppTheme.dark);
      expect(display.invertPages, isTrue);
      expect(display.pageLayout, PageLayoutMode.spreadCover);
      expect(display.bindingDirection, BindingDirection.rightToLeft);
      expect(
        display.copyWith(pageLayout: PageLayoutMode.single).bindingDirection,
        BindingDirection.rightToLeft,
      );
      expect(
        display.copyWith(theme: AppTheme.light, invertPages: false).pageLayout,
        PageLayoutMode.spreadCover,
      );
      expect(
        (await restarted.loadHomeLayout()).items,
        HomeLayout.defaults.items,
      );
    },
  );

  test(
    'legacy display JSON defaults to single without losing settings',
    () async {
      final directory = await Directory.systemTemp.createTemp('legacy-display');
      addTearDown(() => directory.delete(recursive: true));
      final file = File('${directory.path}/home_layout.json');
      final store = JsonSettingsStore(file);
      expect(
        (await store.loadDisplaySettings()).pageLayout,
        PageLayoutMode.single,
      );

      final displayFile = File('${file.path}.display.json');
      await displayFile.writeAsString('{"theme":"dark","invertPages":true}');
      final display = await store.loadDisplaySettings();
      expect(display.theme, AppTheme.dark);
      expect(display.invertPages, isTrue);
      expect(display.pageLayout, PageLayoutMode.single);
      expect(display.bindingDirection, BindingDirection.leftToRight);

      await displayFile.writeAsString('{"pageLayout":"spread"}');
      final legacySpread = await store.loadDisplaySettings();
      expect(legacySpread.pageLayout, PageLayoutMode.spread);
      expect(legacySpread.bindingDirection, BindingDirection.leftToRight);

      await displayFile.writeAsString(
        '{"pageLayout":"future-mode","bindingDirection":"future-direction"}',
      );
      final unknown = await store.loadDisplaySettings();
      expect(unknown.pageLayout, PageLayoutMode.single);
      expect(unknown.bindingDirection, BindingDirection.leftToRight);
    },
  );

  testWidgets('app applies the persisted theme on launch', (tester) async {
    final settings = InMemorySettingsStore();
    await settings.saveDisplaySettings(
      const DisplaySettings(theme: AppTheme.dark),
    );
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: FakeFileAccess(),
          settings: settings,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode,
      ThemeMode.dark,
    );
  }, timeout: const Timeout(Duration(seconds: 60)));

  testWidgets('full-screen toggles chrome and back restores it', (
    tester,
  ) async {
    final calls = <MethodCall>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'SystemChrome.setEnabledSystemUIMode') {
          calls.add(call);
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    final display = ValueNotifier(const DisplaySettings());
    final ids = counterIdGen();
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push<void>(
                context,
                MaterialPageRoute(
                  builder: (_) => WorkspacePage(
                    initial: Workspace.empty(ids),
                    ids: ids,
                    documents: WorkspaceDocuments(
                      AppServices(
                        history: InMemoryHistoryRepository(),
                        fileAccess: FakeFileAccess(),
                        settings: InMemorySettingsStore(),
                      ),
                    ),
                    onChanged: (_) {},
                    display: display,
                    onDisplayChanged: (_) async {},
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
    final menu = find.byTooltip('ワークスペースの表示と操作');
    Future<void> enterFullScreen() async {
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('全画面'));
      await tester.tap(find.text('全画面'));
      await tester.pumpAndSettle();
    }

    await enterFullScreen();
    expect(menu, findsNothing);
    expect(calls.last.arguments, 'SystemUiMode.immersive');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
    expect(calls.last.arguments, 'SystemUiMode.edgeToEdge');
    await enterFullScreen();
    await tester.tap(find.byTooltip('全画面を終了'));
    await tester.pumpAndSettle();
    expect(menu, findsOneWidget);
  }, timeout: const Timeout(Duration(seconds: 60)));
}
