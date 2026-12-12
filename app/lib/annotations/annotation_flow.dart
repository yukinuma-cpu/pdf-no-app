import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import '../editor/page_edit_files.dart';
import '../editor/page_edit_flow.dart';
import '../home/settings_store.dart';
import '../editor/edit_autosave.dart';
import '../platform/file_access.dart';
import '../src/rust/api/annotation_api.dart';
import '../src/rust/api/editor_api.dart';
import 'annotation_errors.dart';
import 'annotation_geometry.dart';
import 'annotation_text.dart';
import 'annotations_page.dart';

typedef AnnotationEditResult = ({PickedDocument? copy});

/// Returns null if the editor closed without saving. [initialPage] is zero-based.
Future<AnnotationEditResult?> editAnnotations(
  BuildContext context, {
  required String title,
  required String documentKey,
  required FileAccessApi access,
  EditDraftStore? drafts,
  EditDraft? restored,
  required SettingsStore settings,
  required int initialPage,
  PdfSignatureCheck checkSignature = pdfHasDigitalSignature,
  SavedPdfValidator validateOutput = validateSavedPdf,
  Future<Directory> Function() temporaryDirectory = getTemporaryDirectory,
  Future<AnnotationSession> Function({required String path}) openSession =
      AnnotationSession.open,
}) async {
  Directory? directory;
  EditAutosave? autosave;
  AnnotationSession? session;
  ValueNotifier<PdfDocument>? preview;
  String? previewPath;
  try {
    final writable = restored == null && await access.canWrite(documentKey);
    final recovery = restored == null
        ? await access.recoverWriteBack(documentKey)
        : WriteBackRecoveryResult.resolved;
    if (!context.mounted) {
      return null;
    }
    if (recovery == WriteBackRecoveryResult.needsReview) {
      await showDialog<void>(
        context: context,
        barrierDismissible: false,
        builder: (context) => AlertDialog(
          title: const Text('前回の保存が中断されました'),
          scrollable: true,
          content: const Text(
            '元のファイルとアプリ内のバックアップを残しています。内容を確認してから、もう一度開いてください。',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('閉じる'),
            ),
          ],
        ),
      );
      return null;
    }

    final temporary = await temporaryDirectory();
    final working = directory = await temporary.createTemp('annotations-');
    final source = File('${working.path}/original.pdf');
    if (restored == null) {
      await copyPdfForEditing(access, documentKey, source);
    } else {
      await File(restored.path).copy(source.path);
    }

    var hasSignature = false;
    try {
      hasSignature = await checkSignature(path: source.path);
    } catch (error) {
      debugPrint('PDF の電子署名の確認: $error');
    }
    if (!context.mounted) {
      return null;
    }
    if (hasSignature) {
      // 注釈コアは署名付き PDF への書き込みを拒否するため、編集画面を開かない。
      await showDialog<void>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('電子署名付きの PDF です'),
          scrollable: true,
          content: const Text('署名を無効にしないため、この PDF には注釈を追加できません。'),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('閉じる'),
            ),
          ],
        ),
      );
      return null;
    }

    final editing = session = drafts == null
        ? await openSession(path: source.path)
        : await AnnotationSession.openIn(
            path: source.path,
            workspace: drafts.workspace,
          );
    final count = await editing.pageCount();
    await pdfrxFlutterInitialize();
    Future<PdfDocument> openPreview(String path) =>
        PdfDocument.openFile(path, useProgressiveLoading: false);

    // Use a separate session to exclude Text appearances from the editor
    // preview while retaining the other PDFium appearances.
    Future<({PdfDocument document, String? filteredPath})> openEditorPreview(
      String path,
    ) async {
      final filtered = await AnnotationSession.open(path: path);
      try {
        var changed = false;
        for (var page = 0; page < count; page++) {
          final annotations = await filtered.listPage(page: page);
          for (final annotation in annotations) {
            if (annotation.subtype == AnnotationSubtype.text) {
              await filtered.delete(page: page, id: annotation.id);
              changed = true;
            }
          }
        }
        if (!changed) {
          return (document: await openPreview(path), filteredPath: null);
        }
        final filteredPath = '$path.preview.pdf';
        await filtered.save(path: filteredPath);
        return (
          document: await openPreview(filteredPath),
          filteredPath: filteredPath,
        );
      } finally {
        filtered.dispose();
      }
    }

    final initialPreview = await openEditorPreview(source.path);
    previewPath = initialPreview.filteredPath;
    final current = preview = ValueNotifier(initialPreview.document);
    if (count == 0 || current.value.pages.length != count) {
      throw StateError(
        'The annotation session and preview disagree on the page count.',
      );
    }
    if (!context.mounted) {
      return null;
    }

    final pages = <PageGeometry>[];
    for (var page = 0; page < count; page++) {
      final geometry = await editing.pageGeometry(page: page);
      pages.add(
        PageGeometry(cropBox: geometry.cropBox, rotation: geometry.rotation),
      );
    }
    if (!context.mounted) {
      return null;
    }

    // Use a fresh target on each attempt. The session tracks its last saved hash.
    var revision = 0;
    String nextOutput() => '${working.path}/edited-${revision++}.pdf';

    final tracker = autosave = await drafts?.track(
      source: source,
      kind: EditKind.annotations,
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
      final next = await openEditorPreview(path);
      final previous = current.value;
      final previousPath = previewPath;
      previewPath = next.filteredPath ?? path;
      current.value = next.document;
      await WidgetsBinding.instance.endOfFrame;
      try {
        await previous.dispose();
        if (next.filteredPath != null) {
          await File(path).delete();
        }
        if (previousPath != null) {
          await File(previousPath).delete();
        }
      } catch (error) {
        debugPrint('注釈プレビューの解放: $error');
      }
    }

    final route = MaterialPageRoute<AnnotationEditResult>(
      builder: (context) => EditActivity(
        autosave: tracker,
        child: ValueListenableBuilder(
          valueListenable: current,
          builder: (context, document, _) =>
              AnnotationsPage<AnnotationEditResult>(
                title: title,
                initialPage: initialPage,
                pages: pages,
                preview: (page) => PdfPageView(
                  key: ObjectKey(document),
                  document: document,
                  pageNumber: page + 1,
                  decoration: const BoxDecoration(color: Colors.white),
                ),
                store: _SessionStore(editing),
                settings: settings,
                textSource: _PdfrxTextSource(current, pages),
                onEdited: tracker?.changed,
                restored: restored != null,
                refreshPreview: refreshPreview,
                canOverwrite: writable,
                save: (name) async {
                  final path = nextOutput();
                  await editing.save(path: path);
                  if (name == null) {
                    await writeBackVerifiedPdf(
                      access,
                      documentKey,
                      path,
                      expectedOriginal: source.path,
                      pageCount: count,
                      validate: validateOutput,
                    );
                    return (copy: null);
                  }
                  await requireValidSavedPdf(path, count, validateOutput);
                  final copy = await createPdf(name, (output) async {
                    await File(path).copy(output);
                  });
                  return (copy: copy);
                },
              ),
        ),
      ),
    );
    if (!context.mounted) return null;
    final result = await Navigator.of(context).push(route);
    await route.completed;
    if (restored != null && result != null) {
      await autosave?.close(clear: true);
      autosave = null;
    }
    return result;
  } catch (error) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(annotationErrorMessage(error))));
    }
    return null;
  } finally {
    await autosave?.close(clear: restored == null);
    try {
      session?.dispose();
      await preview?.value.dispose();
    } catch (error) {
      debugPrint('注釈セッションの解放: $error');
    } finally {
      preview?.dispose();
      try {
        await directory?.delete(recursive: true);
      } catch (error) {
        debugPrint('注釈の一時ファイルの削除: $error');
      }
    }
  }
}

class _PdfrxTextSource implements AnnotationTextSource {
  const _PdfrxTextSource(this.document, this.pages);

  final ValueNotifier<PdfDocument> document;
  final List<PageGeometry> pages;

  @override
  Future<List<AnnotationCharacter>> loadPage(int page) async {
    final raw = await document.value.pages[page].loadText();
    if (raw == null) {
      return const [];
    }
    // PDFium supplies a box per Unicode scalar. Some backends supply boxes
    // indexed by UTF-16 code unit, so use that index when the lengths match.
    final utf16 = raw.charRects.length == raw.fullText.length;
    // pdfrx_engine 0.10.6 subtracts the left/bottom of
    // FPDF_GetPageBoundingBox from FPDFText_GetCharBox. charRects remain
    // unrotated and y-up. Restore the effective crop origin for PDF user space.
    final crop = pages[page].cropBox;
    final characters = <AnnotationCharacter>[];
    var index = 0;
    for (final rune in raw.fullText.runes) {
      final text = String.fromCharCode(rune);
      final box = index < raw.charRects.length ? raw.charRects[index] : null;
      characters.add((
        text: text,
        rect: box == null || box.isEmpty
            ? null
            : RectDto(
                x1: box.left + crop.x1,
                y1: box.bottom + crop.y1,
                x2: box.right + crop.x1,
                y2: box.top + crop.y1,
              ),
      ));
      index += utf16 ? text.length : 1;
    }
    return characters;
  }
}

class _SessionStore implements AnnotationStore {
  const _SessionStore(this.session);

  final AnnotationSession session;

  @override
  Future<List<AnnotationDto>> listPage(int page) =>
      session.listPage(page: page);

  @override
  Future<String> add(AnnotationDto annotation, {bool simplifyInk = false}) =>
      simplifyInk
      ? session.addSimplifiedInk(annotation: annotation)
      : session.add(annotation: annotation);

  @override
  Future<void> update(AnnotationDto annotation) =>
      session.update(annotation: annotation);

  @override
  Future<void> delete(int page, String id) =>
      session.delete(page: page, id: id);

  @override
  Future<bool> undo() => session.undo();

  @override
  Future<bool> redo() => session.redo();

  @override
  Future<bool> canUndo() => session.canUndo();

  @override
  Future<bool> canRedo() => session.canRedo();
}
