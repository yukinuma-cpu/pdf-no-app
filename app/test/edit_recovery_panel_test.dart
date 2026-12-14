import 'package:pdf_no_app/l10n/app_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pdf_no_app/editor/edit_autosave.dart';
import 'package:pdf_no_app/editor/edit_recovery_panel.dart';
import 'package:pdf_no_app/platform/file_access.dart';

const _draft = (
  id: 'draft-test',
  kind: EditKind.annotations,
  documentKey: 'fake',
  title: 'テスト.pdf',
  originalHash: 'old',
  path: 'fake.pdf',
);

class _Recovery implements EditRecovery {
  bool discarded = false;

  @override
  Future<List<EditDraft>> drafts() async => discarded ? [] : [_draft];

  @override
  Future<void> discard(EditDraft draft) async => discarded = true;

  @override
  Future<OriginalStatus> originalStatus(
    EditDraft draft,
    FileAccessApi access,
  ) async => OriginalStatus.changed;
}

class _NoFileAccess implements FileAccessApi {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  testWidgets(
    'warns of external changes and restores only after confirmation',
    (tester) async {
      final recovery = _Recovery();
      EditDraft? restored;
      await tester.pumpWidget(
        MaterialApp(
          locale: Locale('ja'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(
            body: EditRecoveryPanel(
              recovery: recovery,
              initialDrafts: recovery.drafts(),
              access: _NoFileAccess(),
              onRestore: (draft) async => restored = draft,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('前回の編集を復元'));
      await tester.pumpAndSettle();
      expect(find.textContaining('元のPDFは編集開始後に変更されています'), findsOneWidget);
      expect(restored, isNull);
      await tester.tap(find.text('復元'));
      await tester.pumpAndSettle();
      expect(restored, _draft);
      expect(recovery.discarded, isFalse);
    },
  );

  testWidgets('cancel keeps the checkpoint and confirming discard removes it', (
    tester,
  ) async {
    final recovery = _Recovery();
    await tester.pumpWidget(
      MaterialApp(
        locale: Locale('ja'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: EditRecoveryPanel(
            recovery: recovery,
            initialDrafts: recovery.drafts(),
            access: _NoFileAccess(),
            onRestore: (_) async => fail('discard must not restore'),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('破棄'));
    await tester.pumpAndSettle();
    expect(recovery.discarded, isFalse);
    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();
    expect(find.text(_draft.title), findsOneWidget);
    await tester.tap(find.text('破棄'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('破棄する'));
    await tester.pumpAndSettle();
    expect(recovery.discarded, isTrue);
    expect(find.text(_draft.title), findsNothing);
  });
}
