import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/home_layout.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/legal/licenses.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/ui/app.dart';

import 'acceptance_support.dart';

PdfNoApp _app(SettingsStore settings) => PdfNoApp(
  locale: const Locale('ja'),
  services: AppServices(
    history: InMemoryHistoryRepository(),
    fileAccess: FakeFileAccess(),
    settings: settings,
  ),
);

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // iOS のカーソルはフェード・アニメーションで常にフレームを要求し、
  // 検索欄にフォーカスがある間 settle() が終わらない（2026-12-10 CI で再発）。
  EditableText.debugDeterministicCursor = true;
  setUpAll(registerAppLicenses);

  testWidgets('home customization survives app rebuild', (tester) async {
    final directory = await bounded(
      Directory.systemTemp.createTemp('home-layout'),
      'create home fixtures',
    );
    addTearDown(
      () => bounded(directory.delete(recursive: true), 'delete home fixtures'),
    );
    JsonSettingsStore store() =>
        JsonSettingsStore(File('${directory.path}/settings.json'));
    await bounded(tester.pumpWidget(_app(store())), 'mount home');
    await tap(tester, find.byTooltip('ホームをカスタマイズ'));

    Future<void> saved(List<HomeItemType> items) async {
      expect(
        await pumpUntil(tester, 'save home order $items', () async {
          final layout = await store().loadHomeLayout();
          return listEquals(layout.items, items);
        }),
        isTrue,
      );
      await settle(tester);
    }

    final removeWorkspace = find.byTooltip('ワークスペースを削除').hitTestable();
    await waitFor(tester, removeWorkspace);
    await tap(tester, removeWorkspace);
    await saved([
      HomeItemType.openFiles,
      HomeItemType.folders,
      HomeItemType.recentFiles,
    ]);
    final remove = find.byTooltip('最近のファイルを削除').hitTestable();
    await waitFor(tester, remove);
    await tap(tester, remove);
    await saved([HomeItemType.openFiles, HomeItemType.folders]);
    final removeLibrary = find.byTooltip('ライブラリを削除').hitTestable();
    await waitFor(tester, removeLibrary);
    await tap(tester, removeLibrary);
    await saved([HomeItemType.openFiles]);
    await tester.ensureVisible(find.text('ワークスペース'));
    final add = find.text('ワークスペース').hitTestable();
    await waitFor(tester, add);
    await tap(tester, add);
    await saved([HomeItemType.openFiles, HomeItemType.workspaces]);
    tester
        .widget<ReorderableListView>(find.byType(ReorderableListView))
        .onReorderItem!(1, 0);
    await saved([HomeItemType.workspaces, HomeItemType.openFiles]);

    await bounded(tester.pumpWidget(const SizedBox.shrink()), 'unmount home');
    await bounded(
      tester.pumpWidget(_app(store())),
      'rebuild with saved settings',
    );
    final workspace = find.widgetWithText(OutlinedButton, 'ワークスペース');
    final open = find.byKey(const Key('open-files'));
    await waitFor(tester, workspace);
    expect(
      await pumpUntil(
        tester,
        'load customized home',
        () => find.text('最近のファイル').evaluate().isEmpty,
      ),
      isTrue,
    );
    expect(
      tester.getTopLeft(workspace).dx,
      lessThan(tester.getTopLeft(open).dx),
    );
    final screenshot = await screenshots(tester);
    await screenshot('home-customized');
  }, timeout: const Timeout(Duration(minutes: 3)));

  testWidgets('license screen lists PDFium and rusqlite', (tester) async {
    await bounded(
      tester.pumpWidget(_app(InMemorySettingsStore())),
      'mount home',
    );
    await chooseMenuItem(tester, find.byTooltip('その他'), 'ライセンス');
    await waitFor(tester, find.byType(LicensePage));
    final list = find.descendant(
      of: find.byType(LicensePage),
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is ListView &&
            widget.childrenDelegate is SliverChildBuilderDelegate,
      ),
    );
    await waitFor(tester, list);
    final scrollable = find
        .descendant(of: list, matching: find.byType(Scrollable))
        .first;
    final screenshot = await screenshots(tester);
    for (final package in ['PDFium', 'rusqlite']) {
      final row = find.textContaining(RegExp('^$package ')).hitTestable();
      expect(
        await pumpUntil(tester, 'find $package in licenses', () {
          if (row.evaluate().isNotEmpty) return true;
          final position = tester.state<ScrollableState>(scrollable).position;
          if (position.hasContentDimensions && position.extentAfter > 0) {
            position.jumpTo(
              position.pixels +
                  (position.viewportDimension * 0.6).clamp(
                    0.0,
                    position.extentAfter,
                  ),
            );
          }
          return false;
        }),
        isTrue,
      );
      expect(row, findsOneWidget);
      await screenshot('licenses-$package');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
