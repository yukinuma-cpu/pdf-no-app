import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../annotations/annotation_geometry.dart';
import '../editor/page_edit_files.dart';
import '../editor/page_edit_flow.dart';
import '../editor/pdf_action_messages.dart';
import '../home/settings_store.dart';
import '../editor/edit_autosave.dart';
import '../l10n/app_localizations.dart';
import '../platform/file_access.dart';
import '../src/rust/api/annotation_api.dart';
import '../src/rust/api/forms_api.dart';
import 'form_errors.dart';
import 'form_store.dart';
import 'forms_page.dart';

typedef FormEditResult = ({PickedDocument? copy});

Future<FormEditResult?> editForms(
  BuildContext context, {
  required String title,
  required String documentKey,
  required FileAccessApi access,
  EditDraftStore? drafts,
  EditDraft? restored,
  required SettingsStore settings,
  required int initialPage,
}) async {
  final l10n = AppLocalizations.of(context);
  Directory? directory;
  EditAutosave? autosave;
  Object? routeResult;
  FormSession? session;
  ValueNotifier<PdfDocument>? preview;
  try {
    final writable = restored == null
        ? await checkPdfWriteAccess(context, access, documentKey)
        : false;
    if (writable == null || !context.mounted) return null;

    final temporary = await getTemporaryDirectory();
    final working = directory = await temporary.createTemp('forms-');
    final source = File('${working.path}/original.pdf');
    if (restored == null) {
      await copyPdfForEditing(access, documentKey, source);
    } else {
      await File(restored.path).copy(source.path);
    }

    final editing = session = await FormSession.openIn(
      path: source.path,
      workspace: drafts?.workspace,
    );
    final store = SessionFormStore(editing);
    // F1 allows reading XFA fields and checks editability at save time.
    // Probe on a disposable output before presenting even an empty form.
    var revision = 0;
    String nextOutput() => '${working.path}/form-${revision++}.pdf';
    final probe = nextOutput();
    await editing.save(path: probe);
    await File(probe).delete();
    final fields = await store.fields();
    if (!context.mounted) {
      return null;
    }
    if (fields.isEmpty) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(l10n.noPdfFormFields)));
      return null;
    }

    final pages = <PageGeometry>[];
    final geometry = await AnnotationSession.open(path: source.path);
    try {
      final count = await geometry.pageCount();
      for (var page = 0; page < count; page++) {
        final item = await geometry.pageGeometry(page: page);
        pages.add(PageGeometry(cropBox: item.cropBox, rotation: item.rotation));
      }
    } finally {
      geometry.dispose();
    }
    await pdfrxFlutterInitialize();
    Future<PdfDocument> openPreview(String path) =>
        PdfDocument.openFile(path, useProgressiveLoading: false);

    final current = preview = ValueNotifier(await openPreview(source.path));
    if (pages.isEmpty || pages.length != current.value.pages.length) {
      throw StateError('Form page count differs from the preview.');
    }
    String? previewPath;
    final tracker = autosave = await drafts?.track(
      source: source,
      kind: EditKind.forms,
      documentKey: documentKey,
      title: title,
      restored: restored,
      onError: () => showAutosaveError(context),
      onLimit: (reason) => showAutosaveLimit(context, reason, drafts.maxDrafts),
      save: (path) => editing.save(path: path),
    );
    Future<void> refreshPreview() async {
      final path = nextOutput();
      await editing.save(path: path);
      final next = await openPreview(path);
      final previous = current.value;
      final previousPath = previewPath;
      previewPath = path;
      current.value = next;
      await WidgetsBinding.instance.endOfFrame;
      await previous.dispose();
      if (previousPath != null) {
        await File(previousPath).delete();
      }
    }

    if (!await settings.loadFormScriptNoticeSeen() && context.mounted) {
      await _notice(context, l10n.formFilling, l10n.pdfFormScriptsUnavailable);
      await settings.saveFormScriptNoticeSeen();
    }
    if (!context.mounted) {
      return null;
    }
    final route = MaterialPageRoute<Object>(
      builder: (context) => EditActivity(
        autosave: tracker,
        child: ValueListenableBuilder(
          valueListenable: current,
          builder: (context, document, _) => FormsPage<Object>(
            title: title,
            initialPage: initialPage,
            pages: pages,
            initialFields: fields,
            store: store,
            canOverwrite: writable,
            discardResult: EditExit.discarded,
            autosave: tracker,
            refreshPreview: refreshPreview,
            preview: (page) => PdfPageView(
              key: ObjectKey(document),
              document: document,
              pageNumber: page + 1,
              decoration: const BoxDecoration(color: Colors.white),
            ),
            save: (name) async {
              final path = nextOutput();
              await editing.save(path: path);
              if (name == null) {
                await writeBackVerifiedPdf(
                  access,
                  documentKey,
                  path,
                  expectedOriginal: source.path,
                  pageCount: pages.length,
                  validate: validateSavedPdf,
                );
                return (copy: null);
              }
              await requireValidSavedPdf(path, pages.length, validateSavedPdf);
              final copy = await createPdf(name, (output) async {
                await File(path).copy(output);
              }, fallback: l10n.defaultPdfFileName);
              return (copy: copy);
            },
          ),
        ),
      ),
    );
    routeResult = await Navigator.of(context).push(route);
    await route.completed;
    return routeResult is FormEditResult ? routeResult : null;
  } catch (error) {
    if (context.mounted) {
      final message =
          pdfReadMessage(AppLocalizations.of(context), pdfErrorCode(error)) ??
          formErrorMessage(
            AppLocalizations.of(context),
            error,
            fallback: l10n.openFormFailed,
          );
      await _notice(context, l10n.formFilling, message);
    }
    return null;
  } finally {
    await autosave?.close(
      clear: shouldClearEditDraft<FormEditResult>(routeResult),
    );
    try {
      session?.dispose();
      await preview?.value.dispose();
    } catch (error) {
      debugPrint('フォームセッションの解放: $error');
    } finally {
      preview?.dispose();
      try {
        await directory?.delete(recursive: true);
      } catch (error) {
        debugPrint('フォームの一時ファイルの削除: $error');
      }
    }
  }
}

Future<void> _notice(BuildContext context, String title, String message) =>
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(AppLocalizations.of(context).close),
          ),
        ],
      ),
    );
