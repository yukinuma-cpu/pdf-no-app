import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/home/home_customize_page.dart';
import 'package:pdf_no_app/home/home_layout.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/l10n/app_localizations.dart';

void main() {
  testWidgets('reordering and adding or removing items persist', (
    tester,
  ) async {
    final settings = InMemorySettingsStore();
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: HomeCustomizePage(
          initial: HomeLayout.defaults,
          settings: settings,
        ),
      ),
    );
    // ドラッグ操作のジェスチャ再現はプラットフォーム差で不安定なため、
    // リストの並べ替えコールバックを直接呼んで保存までを検証する。
    expect(find.byKey(const ValueKey('drag-recentFiles')), findsOneWidget);
    tester
        .widget<ReorderableListView>(find.byType(ReorderableListView))
        .onReorderItem!(3, 0);
    await tester.pumpAndSettle();
    expect((await settings.loadHomeLayout()).items, [
      HomeItemType.recentFiles,
      HomeItemType.workspaces,
      HomeItemType.openFiles,
      HomeItemType.folders,
    ]);

    await tester.tap(find.byTooltip('最近のファイルを削除'));
    await tester.pumpAndSettle();
    expect((await settings.loadHomeLayout()).items, [
      HomeItemType.workspaces,
      HomeItemType.openFiles,
      HomeItemType.folders,
    ]);
    expect(find.byTooltip('PDFを開くを削除'), findsNothing);

    await tester.ensureVisible(find.text('最近のファイル'));
    await tester.tap(find.text('最近のファイル'));
    await tester.pumpAndSettle();
    expect((await settings.loadHomeLayout()).items, HomeLayout.defaults.items);

    await tester.ensureVisible(find.byTooltip('ライブラリを削除'));
    await tester.tap(find.byTooltip('ライブラリを削除'));
    await tester.pumpAndSettle();
    expect(
      (await settings.loadHomeLayout()).items,
      isNot(contains(HomeItemType.folders)),
    );
    await tester.ensureVisible(find.text('ライブラリ'));
    await tester.tap(find.text('ライブラリ'));
    await tester.pumpAndSettle();
    expect((await settings.loadHomeLayout()).items.last, HomeItemType.folders);

    expect(find.text('履歴のカレンダー'), findsNothing);
    await tester.ensureVisible(find.text('起動時に前回のワークスペースを開く'));
    expect(await settings.loadAutoRestoreWorkspace(), isFalse);
    await tester.tap(find.text('起動時に前回のワークスペースを開く'));
    await tester.pumpAndSettle();
    expect(await settings.loadAutoRestoreWorkspace(), isTrue);
  });
}
