import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdfrx/pdfrx.dart';

import 'edit_autosave.dart';
import '../platform/file_access.dart';
import '../src/rust/api/editor_api.dart';
import '../src/rust/api/password_api.dart';
import 'page_edit_dialogs.dart';
import 'page_edit_files.dart';
import 'page_history.dart';
import 'page_organizer.dart';
import 'pdf_action_messages.dart';
import 'pdf_password_protection.dart';
import 'pdf_save_options.dart';

Future<void> exportSplitPdfs(
  BuildContext context,
  List<String> paths,
  Future<void> Function(String path) export,
) async {
  var saved = 0;
  String? errorMessage;

  void showProgress() {
    final remaining = paths.length - saved;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            '${errorMessage ?? ''}${paths.length} 件中 $saved 件を書き出しました。残り $remaining 件です。',
          ),
        ),
        snackBarAnimationStyle: AnimationStyle.noAnimation,
      );
  }

  try {
    for (final path in paths) {
      if (!context.mounted) return;
      showProgress();
      await export(path);
      saved++;
    }
  } on PlatformException catch (error) {
    if (error.code != 'cancelled') {
      debugPrint('分割したPDFの書き出し: $error');
      errorMessage = 'PDFを書き出せませんでした。 ';
    }
  }
  if (context.mounted) showProgress();
}

typedef OrganizerResult = ({PageHistory history, PickedDocument? copy});
typedef PdfSignatureCheck = Future<bool> Function({required String path});

Future<bool?> checkPdfWriteAccess(
  BuildContext context,
  FileAccessApi access,
  String documentKey,
) async {
  if (await reviewPendingWriteBack(context, access, documentKey) ||
      !context.mounted) {
    return null;
  }
  return access.canWrite(documentKey);
}

Future<bool> reviewPendingWriteBack(
  BuildContext context,
  FileAccessApi access,
  String documentKey,
) async {
  final recovery = await access.recoverWriteBack(documentKey);
  if (!context.mounted) {
    return false;
  }
  if (recovery == WriteBackRecoveryResult.needsReview) {
    final export = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: const Text('前回の保存が中断されました'),
        content: const Text('バックアップを確認し、別のファイルとして書き出せます。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('閉じる'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('バックアップを書き出す'),
          ),
        ],
      ),
    );
    if (export == true && context.mounted) {
      await _exportWriteBackBackup(context, access, documentKey);
    }
    return true;
  }
  return false;
}

Future<void> _exportWriteBackBackup(
  BuildContext context,
  FileAccessApi access,
  String documentKey,
) async {
  Directory? directory;
  String? message;
  try {
    directory = await (await getTemporaryDirectory()).createTemp(
      'writeback-export-',
    );
    if (await access.copyWriteBackBackup(documentKey, directory.path)) {
      if (!context.mounted) return;
      await access.exportPdf('${directory.path}/original-backup.pdf');
      message = 'バックアップを書き出しました。';
    } else {
      message = '書き出せるバックアップを確認できませんでした。';
    }
  } on PlatformException catch (error) {
    if (error.code != 'cancelled') message = 'バックアップを書き出せませんでした。';
  } on FileSystemException {
    message = 'バックアップを書き出せませんでした。';
  } finally {
    try {
      await directory?.delete(recursive: true);
    } on FileSystemException catch (error) {
      debugPrint('バックアップの一時コピーの削除: $error');
    }
  }
  if (context.mounted && message != null) {
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(SnackBar(content: Text(message)));
  }
}

Future<OrganizerResult?> organizePdf(
  BuildContext context, {
  required String title,
  required String documentKey,
  required FileAccessApi access,
  EditDraftStore? drafts,
  EditDraft? restored,
  PdfEncryptor encrypt = encryptPdf,
  PdfSignatureCheck checkSignature = pdfHasDigitalSignature,
  SavedPdfValidator validateOutput = validateSavedPdf,
  Future<Directory> Function() temporaryDirectory = getTemporaryDirectory,
}) async {
  final writable = restored == null
      ? await checkPdfWriteAccess(context, access, documentKey)
      : false;
  if (writable == null || !context.mounted) {
    return null;
  }

  final temporary = await temporaryDirectory();
  final directory = await temporary.createTemp('page-organizer-');
  PdfDocument? document;
  EditAutosave? autosave;
  Object? routeResult;
  try {
    final source = File('${directory.path}/original.pdf');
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
      await showPdfEditRestriction(context, signedPdfMessage);
      return null;
    }

    final EditorSession editor;
    try {
      editor = await EditorSession.open(path: source.path);
    } catch (error) {
      final message = pdfEditRestriction(error);
      if (message == null) rethrow;
      if (context.mounted) await showPdfEditRestriction(context, message);
      return null;
    }
    final int count;
    try {
      count = await editor.pageCount();
    } finally {
      editor.dispose();
    }

    await pdfrxFlutterInitialize();
    final preview = document = await PdfDocument.openFile(
      source.path,
      useProgressiveLoading: false,
    );
    if (count == 0 || preview.pages.length != count) {
      throw StateError('The editor and preview disagree on the page count.');
    }
    if (!context.mounted) {
      return null;
    }
    final history = PageHistory(count);
    final tracker = autosave = await drafts?.track(
      source: source,
      kind: EditKind.pages,
      documentKey: documentKey,
      title: title,
      restored: restored,
      onError: () => showAutosaveError(context),
      onLimit: (reason) => showAutosaveLimit(context, reason, drafts.maxDrafts),
      save: (path) async {
        final edits = history.edits.toList();
        await writePageEdits(
          source.path,
          edits,
          (editor) => editor.save(path: path),
          workspace: drafts.workspace,
        );
      },
    );
    history.onEdited = tracker?.changed;
    final editedPath = '${directory.path}/edited.pdf';
    Future<int> saveEdits() => writePageEdits(
      source.path,
      history.edits,
      (editor) => editor.save(path: editedPath),
    );
    void notifyExcludedWidgets(int count) {
      if (count > 0 && context.mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('フォーム欄は複製されません')));
      }
    }

    Future<void> prepareOutput(
      String path,
      int pages,
      PdfSaveOptions options,
    ) async {
      await requireValidSavedPdf(path, pages, validateOutput);
      final protection = options.protection;
      if (protection != null) {
        if (hasSignature || await checkSignature(path: source.path)) {
          throw StateError('電子署名付きのPDFは暗号化できません。');
        }
        await protectSavedPdf(path, protection, encrypt: encrypt);
      }
    }

    final route = MaterialPageRoute<Object>(
      builder: (routeContext) => EditActivity(
        autosave: tracker,
        child: PageOrganizer(
          title: title,
          history: history,
          thumbnail: (page) {
            final number = page.original;
            if (number != null) {
              return RotatedBox(
                quarterTurns: page.turns,
                child: PdfPageView(
                  document: preview,
                  pageNumber: number + 1,
                  maximumDpi: 36,
                ),
              );
            }
            final size = preview.pages[page.sizeSource!];
            return RotatedBox(
              quarterTurns: page.turns,
              child: Center(
                child: AspectRatio(
                  aspectRatio: size.width / size.height,
                  child: const ColoredBox(color: Colors.white),
                ),
              ),
            );
          },
          onOverwrite: !writable
              ? null
              : () async {
                  final pageCount = history.pages.length;
                  final excluded = await saveEdits();
                  await writeBackVerifiedPdf(
                    access,
                    documentKey,
                    editedPath,
                    expectedOriginal: source.path,
                    pageCount: pageCount,
                    validate: validateOutput,
                  );
                  if (routeContext.mounted) {
                    Navigator.pop(routeContext, (history: history, copy: null));
                    notifyExcludedWidgets(excluded);
                  }
                },
          onSaveAs: (options) async {
            final pageCount = history.pages.length;
            final excluded = await saveEdits();
            await prepareOutput(editedPath, pageCount, options);
            final copy = await savePdfCopy(options, File(editedPath));
            if (routeContext.mounted) {
              Navigator.pop(routeContext, (history: history, copy: copy));
              notifyExcludedWidgets(excluded);
            }
          },
          inspectExport: (pages) async {
            late List<OmittedPageAnnotation> omissions;
            await writePageEdits(source.path, history.edits, (editor) async {
              omissions = await editor.omittedPageAnnotations(
                pages: Uint32List.fromList(pages),
              );
            });
            return omissions;
          },
          onExtract: (pages, options) async {
            final output = await directory.createTemp('extract-');
            try {
              final path = '${output.path}/${pdfName(options.name)}';
              final excluded = await writePageEdits(
                source.path,
                history.edits,
                (editor) => editor.extract(pages: pages, path: path),
              );
              await prepareOutput(path, pages.length, options);
              await access.exportPdf(path);
              notifyExcludedWidgets(excluded);
            } finally {
              await output.delete(recursive: true);
            }
          },
          onSplit: (ranges, options) async {
            final output = await directory.createTemp('split-');
            try {
              final filename = pdfName(
                options.name.replaceAll(RegExp(r'[:*?"<>|]'), '_'),
              );
              final base = filename.substring(0, filename.length - 4);
              final paths = <String>[];
              final excluded = await writePageEdits(
                source.path,
                history.edits,
                (editor) async {
                  paths.addAll(
                    await editor.split(
                      starts: [for (final range in ranges) range.start],
                      ends: [for (final range in ranges) range.end],
                      outputDir: output.path,
                      baseName: base,
                    ),
                  );
                },
              );
              for (var i = 0; i < paths.length; i++) {
                await prepareOutput(
                  paths[i],
                  ranges[i].end - ranges[i].start,
                  options,
                );
              }
              notifyExcludedWidgets(excluded);
              if (routeContext.mounted) {
                await exportSplitPdfs(routeContext, paths, access.exportPdf);
              }
            } finally {
              await output.delete(recursive: true);
            }
          },
          onCrop: (context, index) async {
            await saveEdits();
            final snapshot = await PdfDocument.openFile(
              editedPath,
              useProgressiveLoading: false,
            );
            try {
              if (!context.mounted) {
                return null;
              }
              final page = snapshot.pages[index];
              return await askPageCrop(
                context,
                Size(page.width, page.height),
                PdfPageView(document: snapshot, pageNumber: index + 1),
              );
            } finally {
              await snapshot.dispose();
            }
          },
        ),
      ),
    );
    if (!context.mounted) return null;
    routeResult = await Navigator.of(context).push(route);
    await route.completed;
    return routeResult is OrganizerResult ? routeResult : null;
  } finally {
    await autosave?.close(
      clear: shouldClearEditDraft<OrganizerResult>(routeResult),
    );
    try {
      await document?.dispose();
    } catch (error) {
      debugPrint('サムネイルの解放: $error');
    }
    try {
      await directory.delete(recursive: true);
    } catch (error) {
      debugPrint('ページ整理の一時ファイルの削除: $error');
    }
  }
}

Future<PickedDocument?> pickAndMergePdfs(
  BuildContext context,
  FileAccessApi access,
) async {
  final picked = await access.pickPdfs();
  if (picked.isEmpty || !context.mounted) {
    return null;
  }
  if (picked.length < 2) {
    ScaffoldMessenger.of(context)
        .showSnackBar(const SnackBar(content: Text('結合するPDFを2件以上選択してください。')));
    return null;
  }
  final order = picked.toList();
  final accepted = await showDialog<bool>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: const Text('PDFの結合順'),
        content: SizedBox(
          width: 420,
          height: 280,
          child: ReorderableListView.builder(
            buildDefaultDragHandles: false,
            itemCount: order.length,
            onReorderItem: (from, to) {
              setState(() {
                order.insert(to, order.removeAt(from));
              });
            },
            itemBuilder: (context, index) {
              final item = order[index];
              return ListTile(
                key: ObjectKey(item),
                leading: Text('${index + 1}'),
                title: Text(item.displayName),
                trailing: ReorderableDragStartListener(
                  index: index,
                  child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Icon(Icons.drag_handle, semanticLabel: '結合順を変更'),
                  ),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('次へ'),
          ),
        ],
      ),
    ),
  );
  if (accepted != true || !context.mounted) {
    return null;
  }
  final temporary = await getTemporaryDirectory();
  final directory = await temporary.createTemp('merge-');
  final paths = <String>[];
  final omissions = <OmittedPageAnnotation>[];
  try {
    for (final item in order) {
      final input = File('${directory.path}/${paths.length}.pdf');
      await copyPdfForEditing(access, item.documentKey, input);
      paths.add(input.path);
      try {
        final editor = await EditorSession.open(path: input.path);
        try {
          omissions.addAll(await editor.omittedPageAnnotations());
        } finally {
          editor.dispose();
        }
      } catch (error) {
        final message = pdfEditRestriction(error);
        if (message == null) rethrow;
        if (context.mounted) {
          await showPdfEditRestriction(
            context,
            message,
            fileName: item.displayName,
          );
        }
        return null;
      }
      if (!context.mounted) return null;
    }
    if (!context.mounted) return null;
    if (!await confirmOmittedPageAnnotations(context, omissions) ||
        !context.mounted) {
      return null;
    }
    final name = await askPdfName(context, '結合.pdf');
    if (name == null || !context.mounted) return null;
    return await createPdf(
      name,
      (output) => mergePdfs(paths: paths, output: output),
    );
  } finally {
    await directory.delete(recursive: true);
  }
}
