import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
import '../src/rust/api/editor_api.dart';
import 'edit_autosave.dart';
import 'page_edit_dialogs.dart';
import 'page_edit_files.dart';
import 'page_history.dart';
import 'page_ranges.dart';
import 'pdf_action_messages.dart';
import 'pdf_save_options.dart';
import 'unsaved_edit_dialog.dart';

enum _PageAction { duplicate, split, crop, resize, pageNumbers, watermark }

Future<bool> confirmPageAction(
  BuildContext context,
  String message,
  String action, {
  String? detail,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(message),
        scrollable: true,
        content: detail == null ? null : Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: Text(AppLocalizations.of(context).cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<bool> confirmPdfOverwrite(BuildContext context) => confirmPageAction(
  context,
  AppLocalizations.of(context).confirmOverwritePdf,
  AppLocalizations.of(context).overwriteSave,
);

Future<bool> confirmOmittedPageAnnotations(
  BuildContext context,
  Iterable<OmittedPageAnnotation> omissions,
) async {
  if (!context.mounted) return false;
  final l10n = AppLocalizations.of(context);
  final counts = <String, int>{};
  for (final omission in omissions) {
    final label = switch (omission.subtype) {
      'Widget' => l10n.formFieldsAndValues,
      'Ink' => l10n.inkAndSignatures,
      'FreeText' => l10n.freeTextAnnotation,
      'Text' => l10n.stickyNote,
      'Highlight' => l10n.highlight,
      'Stamp' => l10n.stamp,
      'Line' ||
      'Square' ||
      'Circle' ||
      'Polygon' ||
      'PolyLine' => l10n.shapeAnnotation,
      'Popup' => l10n.popupAnnotation,
      _ => l10n.otherAnnotations,
    };
    final int added = omission.count;
    counts.update(label, (count) => count + added, ifAbsent: () => added);
  }
  if (counts.isEmpty) return true;
  return confirmPageAction(
    context,
    l10n.omittedItemsTitle,
    l10n.continueAction,
    detail: [
      for (final entry in counts.entries)
        l10n.omittedAnnotationCount(entry.key, entry.value),
    ].join('\n'),
  );
}

Future<String?> askPdfName(BuildContext context, String suggested) async =>
    (await askPdfSaveOptions(context, suggested, canProtect: false))?.name;

class PageOrganizer extends StatefulWidget {
  const PageOrganizer({
    super.key,
    required this.title,
    required this.history,
    required this.thumbnail,
    required this.onSaveAs,
    required this.onExtract,
    this.inspectExport,
    this.onOverwrite,
    this.onSplit,
    this.onCrop,
  });

  final String title;
  final PageHistory history;
  final Widget Function(OrganizedPage) thumbnail;
  final Future<void> Function()? onOverwrite;
  final Future<void> Function(PdfSaveOptions options) onSaveAs;
  final Future<void> Function(List<int> pages, PdfSaveOptions options)
  onExtract;
  final Future<List<OmittedPageAnnotation>> Function(List<int> pages)?
  inspectExport;
  final Future<void> Function(List<PageRange> ranges, PdfSaveOptions options)?
  onSplit;
  final Future<CropChoice?> Function(BuildContext context, int page)? onCrop;

  @override
  State<PageOrganizer> createState() => _PageOrganizerState();
}

class _PageOrganizerState extends State<PageOrganizer> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  PageHistory get _history => widget.history;
  bool _busy = false;
  bool _confirmingExit = false;
  double _backDrag = 0;

  Future<void> _confirmExit() async {
    if (_busy || _confirmingExit || !_history.canUndo) return;
    _confirmingExit = true;
    final action = await askUnsavedEditAction(context);
    _confirmingExit = false;
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    switch (action) {
      case UnsavedEditAction.discard:
        Navigator.pop(context, EditExit.discarded);
      case UnsavedEditAction.save:
        await _save(overwrite: widget.onOverwrite != null);
      case null:
        break;
    }
  }

  Future<void> _save({required bool overwrite}) => _run(() async {
    if (overwrite) {
      if (await confirmPdfOverwrite(context) && mounted) {
        await widget.onOverwrite?.call();
      }
    } else {
      final options = await askPdfSaveOptions(
        context,
        l10n.editedPdfName(widget.title),
        offerLibrary: true,
      );
      if (options != null && mounted) {
        await widget.onSaveAs(options);
      }
    }
  });

  // Flutter disables the native iOS back swipe when PopScope blocks the pop.
  Widget _iosBackSwipe(TextDirection direction) => PositionedDirectional(
    start: 0,
    top: 0,
    bottom: 0,
    width: 20,
    child: GestureDetector(
      excludeFromSemantics: true,
      behavior: HitTestBehavior.translucent,
      onHorizontalDragStart: (_) => _backDrag = 0,
      onHorizontalDragUpdate: (details) {
        _backDrag += details.primaryDelta ?? 0;
      },
      onHorizontalDragEnd: (_) {
        final distance = direction == TextDirection.ltr
            ? _backDrag
            : -_backDrag;
        if (distance >= 48) unawaited(_confirmExit());
      },
    ),
  );

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
    });
    try {
      await action();
    } on SavedPdfValidationException {
      if (mounted) _error(l10n.invalidSavedPdf);
    } on PlatformException catch (error) {
      if (mounted && error.code != 'cancelled') {
        _error(pdfWriteBackMessage(l10n, error.code) ?? l10n.processingFailed);
      }
    } catch (error) {
      debugPrint('ページ整理: $error');
      if (mounted) _error(l10n.processingFailedReopen);
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
        });
      }
    }
  }

  void _error(String message) {
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Widget _button(String label, IconData icon, VoidCallback? action) =>
      IconButton(
        tooltip: label,
        icon: Icon(icon),
        onPressed: _busy ? null : action,
      );

  Future<bool> _confirmExport(List<int> pages) async {
    final inspect = widget.inspectExport;
    if (inspect == null) return true;
    final omissions = await inspect(pages);
    return mounted && await confirmOmittedPageAnnotations(context, omissions);
  }

  Future<void> _edit(_PageAction action, List<int> selected) async {
    switch (action) {
      case _PageAction.duplicate:
        setState(() {
          _history.duplicateSelected();
        });
      case _PageAction.split:
        final ranges = await askSplitRanges(
          context,
          _history.pages.length,
          selected,
        );
        if (ranges == null || !mounted) {
          return;
        }
        final pages = {
          for (final range in ranges)
            for (var page = range.start; page < range.end; page++) page,
        };
        if (!await _confirmExport(pages.toList()) || !mounted) return;
        final options = await askPdfSaveOptions(
          context,
          widget.title,
          external: true,
        );
        if (options != null && mounted) {
          await widget.onSplit?.call(ranges, options);
        }
      case _PageAction.crop:
        final choice = await widget.onCrop?.call(context, selected.first);
        if (choice == null || !mounted) {
          return;
        }
        if (selected.length > 1) {
          final apply = await confirmPageAction(
            context,
            choice.rect == null
                ? l10n.confirmResetSelectedCrops
                : l10n.confirmApplyCropToSelection,
            l10n.apply,
          );
          if (!apply || !mounted) {
            return;
          }
        }
        setState(() {
          _history.cropSelected(choice.rect);
        });
      case _PageAction.resize:
        final size = await askPageSize(context);
        if (size != null && mounted) {
          setState(() {
            _history.resizeSelected(size);
          });
        }
      case _PageAction.pageNumbers:
        final settings = await askPageNumbers(context);
        if (settings != null && mounted) {
          setState(() {
            _history.addPageNumbers(settings);
          });
        }
      case _PageAction.watermark:
        final settings = await askTextWatermark(context);
        if (settings != null && mounted) {
          setState(() {
            _history.addTextWatermark(settings);
          });
        }
    }
  }

  @override
  Widget build(BuildContext context) {
    final selected = _history.selectedIndices;
    final hasSelection = selected.isNotEmpty;
    final dirty = _history.canUndo;
    final scaffold = Scaffold(
      appBar: AppBar(
        toolbarHeight: MediaQuery.textScalerOf(context).scale(20) >= 30
            ? 96
            : null,
        titleTextStyle: Theme.of(context).textTheme.titleMedium,
        title: Text(
          l10n.organizePages,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          PopupMenuButton<String>(
            tooltip: l10n.save,
            enabled: !_busy,
            onSelected: (value) => _save(overwrite: value == 'overwrite'),
            itemBuilder: (_) => [
              if (widget.onOverwrite != null)
                PopupMenuItem(
                  value: 'overwrite',
                  enabled: _history.canUndo,
                  child: Text(l10n.overwriteSave),
                ),
              PopupMenuItem(value: 'copy', child: Text(l10n.saveAs)),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: Column(
          children: [
            if (_busy && ModalRoute.isCurrentOf(context) == true)
              const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    widget.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                  Semantics(
                    liveRegion: true,
                    child: Text(
                      l10n.organizerSelection(
                        _history.pages.length,
                        selected.length,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Wrap(
              children: [
                _button(
                  l10n.undo,
                  Icons.undo,
                  _history.canUndo
                      ? () => setState(() {
                          _history.undo();
                        })
                      : null,
                ),
                _button(
                  l10n.redo,
                  Icons.redo,
                  _history.canRedo
                      ? () => setState(() {
                          _history.redo();
                        })
                      : null,
                ),
                _button(
                  l10n.rotateLeft,
                  Icons.rotate_left,
                  hasSelection
                      ? () => setState(() {
                          _history.rotate(-1);
                        })
                      : null,
                ),
                _button(
                  l10n.rotateRight,
                  Icons.rotate_right,
                  hasSelection
                      ? () => setState(() {
                          _history.rotate(1);
                        })
                      : null,
                ),
                _button(
                  l10n.delete,
                  Icons.delete_outline,
                  hasSelection && selected.length < _history.pages.length
                      ? () => _run(() async {
                          if (await confirmPageAction(
                                context,
                                l10n.confirmDeletePages(selected.length),
                                l10n.delete,
                              ) &&
                              mounted) {
                            setState(() {
                              _history.deleteSelected();
                            });
                          }
                        })
                      : null,
                ),
                _button(
                  l10n.insertBlankPage,
                  Icons.note_add_outlined,
                  () => setState(() {
                    _history.insertBlank();
                  }),
                ),
                _button(
                  l10n.extractSelectedPages,
                  Icons.file_download_outlined,
                  hasSelection
                      ? () => _run(() async {
                          if (!await _confirmExport(selected) ||
                              !context.mounted) {
                            return;
                          }
                          final options = await askPdfSaveOptions(
                            context,
                            l10n.extractedPdfName(widget.title),
                            external: true,
                          );
                          if (options != null && mounted) {
                            await widget.onExtract(selected, options);
                          }
                        })
                      : null,
                ),
                PopupMenuButton<_PageAction>(
                  tooltip: l10n.pageActions,
                  enabled: !_busy,
                  onSelected: (action) => _run(() => _edit(action, selected)),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: _PageAction.duplicate,
                      enabled: hasSelection,
                      child: Text(l10n.duplicate),
                    ),
                    PopupMenuItem(
                      value: _PageAction.split,
                      enabled: widget.onSplit != null,
                      child: Text(l10n.splitPagesAction),
                    ),
                    PopupMenuItem(
                      value: _PageAction.crop,
                      enabled: hasSelection && widget.onCrop != null,
                      child: Text(l10n.cropPagesAction),
                    ),
                    PopupMenuItem(
                      value: _PageAction.resize,
                      enabled: hasSelection,
                      child: Text(l10n.pageSizeAction),
                    ),
                    PopupMenuItem(
                      value: _PageAction.pageNumbers,
                      enabled: _history.pages.isNotEmpty,
                      child: Text(l10n.pageNumbersAction),
                    ),
                    PopupMenuItem(
                      value: _PageAction.watermark,
                      enabled: _history.pages.isNotEmpty,
                      child: Text(l10n.watermarkAction),
                    ),
                  ],
                ),
              ],
            ),
            Expanded(
              child: ReorderableListView.builder(
                buildDefaultDragHandles: false,
                itemCount: _history.pages.length,
                onReorderItem: (from, to) {
                  if (!_busy) {
                    setState(() {
                      _history.move(from, to);
                    });
                  }
                },
                itemBuilder: (context, index) {
                  final page = _history.pages[index];
                  final label = page.original == null
                      ? l10n.blankPage
                      : l10n.originalPageNumber(page.original! + 1);
                  return ListTile(
                    key: ValueKey('organizer-page-${page.id}'),
                    selected: _history.isSelected(page.id),
                    onTap: _busy
                        ? null
                        : () => setState(() {
                            _history.toggle(page.id);
                          }),
                    leading: Checkbox(
                      semanticLabel: l10n.selectPageNumber(index + 1),
                      value: _history.isSelected(page.id),
                      onChanged: _busy
                          ? null
                          : (_) => setState(() {
                              _history.toggle(page.id);
                            }),
                    ),
                    title: Row(
                      children: [
                        SizedBox(
                          width: 72,
                          height: 80,
                          child: ExcludeSemantics(
                            child: widget.thumbnail(page),
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            l10n.organizerPageLabel(index + 1, label),
                          ),
                        ),
                      ],
                    ),
                    trailing: ReorderableDragStartListener(
                      key: ValueKey('organizer-drag-${page.id}'),
                      index: index,
                      enabled: !_busy,
                      child: Padding(
                        padding: EdgeInsets.all(12),
                        child: Icon(
                          Icons.drag_handle,
                          semanticLabel: l10n.reorder,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
    return PopScope<Object>(
      canPop: !_busy && !dirty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_confirmExit());
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          scaffold,
          if (!_busy &&
              dirty &&
              Theme.of(context).platform == TargetPlatform.iOS)
            _iosBackSwipe(Directionality.of(context)),
        ],
      ),
    );
  }
}
