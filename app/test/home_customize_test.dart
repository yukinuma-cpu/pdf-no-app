import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/home/home_customize_page.dart';
import 'package:pdf_no_app/home/home_layout.dart';
import 'package:pdf_no_app/home/settings_store.dart';

void main() {
  testWidgets('reordering and adding or removing items persist', (
    tester,
  ) async {
    final settings = InMemorySettingsStore();
    await tester.pumpWidget(
      MaterialApp(
        home: HomeCustomizePage(
          initial: HomeLayout.defaults,
          settings: settings,
        ),
      ),
    );
    final gesture = await tester.startGesture(
      tester.getCenter(find.byKey(const ValueKey('drag-recentFiles'))),
    );
    await gesture.moveBy(const Offset(0, -24));
    await tester.pump();
    await gesture.moveBy(const Offset(0, -56));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();
    expect((await settings.loadHomeLayout()).items, [
      HomeItemType.recentFiles,
      HomeItemType.openFiles,
    ]);

    await tester.tap(find.byTooltip('最近のファイルを削除'));
    await tester.pumpAndSettle();
    expect((await settings.loadHomeLayout()).items, [HomeItemType.openFiles]);
    expect(find.byTooltip('PDFを開くを削除'), findsNothing);

    await tester.tap(find.text('最近のファイル'));
    await tester.pumpAndSettle();
    expect((await settings.loadHomeLayout()).items, HomeLayout.defaults.items);
  });
}
