import 'package:flutter/widgets.dart' show Locale;
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/ui/app.dart';

void main() {
  testWidgets('purchase screen is reachable from the home app bar', (
    tester,
  ) async {
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: FakeFileAccess(),
          settings: InMemorySettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('その他'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('広告を削除・応援'));
    await tester.pumpAndSettle();

    expect(find.text('広告削除と応援'), findsOneWidget);
    expect(find.text('購入機能を利用できません。'), findsOneWidget);
  });

  testWidgets('starts on the home screen with injected services', (
    tester,
  ) async {
    await tester.pumpWidget(
      PdfNoApp(
        locale: const Locale('ja'),
        services: AppServices(
          history: InMemoryHistoryRepository(),
          fileAccess: FakeFileAccess(),
          settings: InMemorySettingsStore(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('PDFのアプリ'), findsOneWidget);
    expect(find.text('最近開いたPDFはありません'), findsOneWidget);
  });
}
