import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/app_services.dart';
import 'package:pdf_no_app/history/in_memory_history_repository.dart';
import 'package:pdf_no_app/home/settings_store.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/ui/app.dart';

void main() {
  testWidgets('starts on the home screen with injected services', (
    tester,
  ) async {
    await tester.pumpWidget(
      PdfNoApp(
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
