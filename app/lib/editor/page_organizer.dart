import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'edit_autosave.dart';
import 'page_edit_dialogs.dart';
import 'page_edit_files.dart';
import 'page_history.dart';
import 'page_ranges.dart';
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
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ??
    false;

Future<String?> askPdfName(BuildContext context, String suggested) async {
  var name = suggested;
  return showDialog<String>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('ファイル名'),
      scrollable: true,
      content: TextFormField(
        initialValue: suggested,
        autofocus: true,
        onChanged: (value) => name = value,
        onFieldSubmitted: (value) => Navigator.pop(context, value),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('キャンセル'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, name),
          child: const Text('保存'),
        ),
      ],
    ),
  );
}

class PageOrganizer extends StatefulWidget {
  const PageOrganizer({
    super.key,
    required this.title,
    required this.history,
    required this.thumbnail,
    required this.onSaveAs,
    required this.onExtract,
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
  final Future<void> Function(List<PageRange> ranges, PdfSaveOptions options)?
  onSplit;
  final Future<CropChoice?> Function(BuildContext context, int page)? onCrop;

  @override
  State<PageOrganizer> createState() => _PageOrganizerState();
}

class _PageOrganizerState extends State<PageOrganizer> {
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
      if (await confirmPageAction(context, '元のPDFを上書きしますか？', '上書き') &&
          mounted) {
        await widget.onOverwrite?.call();
      }
    } else {
      final options = await askPdfSaveOptions(context, '編集済み_${widget.title}');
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
      _error('保存用の PDF を確認できなかったため保存を中止しました。');
    } on PlatformException catch (error) {
      switch (error.code) {
        case 'cancelled':
          break;
        case 'original_changed':
          _error('編集中に元のPDFが変更されました。別名で保存してください。');
        case 'permission_lost':
          _error('書き込みできません。別名で保存してください。');
        default:
          _error('処理に失敗しました。');
      }
    } catch (error) {
      debugPrint('ページ整理: $error');
      _error('処理に失敗しました。PDFを開き直してからお試しください。');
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
        final options = await askPdfSaveOptions(context, widget.title);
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
                ? '選択した全ページのトリミングをリセットしますか？'
                : '選択した全ページに同じ矩形を適用しますか？',
            '適用',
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
        title: const Text('ページを整理'),
        actions: [
          PopupMenuButton<String>(
            tooltip: '保存',
            enabled: !_busy,
            onSelected: (value) => _save(overwrite: value == 'overwrite'),
            itemBuilder: (_) => [
              if (widget.onOverwrite != null)
                PopupMenuItem(
                  value: 'overwrite',
                  enabled: _history.canUndo,
                  child: const Text('上書き保存'),
                ),
              const PopupMenuItem(value: 'copy', child: Text('別名保存')),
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
                      '${_history.pages.length} ページ · ${selected.length} 選択',
                    ),
                  ),
                ],
              ),
            ),
            Wrap(
              children: [
                _button(
                  '元に戻す',
                  Icons.undo,
                  _history.canUndo
                      ? () => setState(() {
                          _history.undo();
                        })
                      : null,
                ),
                _button(
                  'やり直す',
                  Icons.redo,
                  _history.canRedo
                      ? () => setState(() {
                          _history.redo();
                        })
                      : null,
                ),
                _button(
                  '左に回転',
                  Icons.rotate_left,
                  hasSelection
                      ? () => setState(() {
                          _history.rotate(-1);
                        })
                      : null,
                ),
                _button(
                  '右に回転',
                  Icons.rotate_right,
                  hasSelection
                      ? () => setState(() {
                          _history.rotate(1);
                        })
                      : null,
                ),
                _button(
                  '削除',
                  Icons.delete_outline,
                  hasSelection && selected.length < _history.pages.length
                      ? () => _run(() async {
                          if (await confirmPageAction(
                                context,
                                '${selected.length} ページを削除しますか？',
                                '削除',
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
                  '白紙を挿入',
                  Icons.note_add_outlined,
                  () => setState(() {
                    _history.insertBlank();
                  }),
                ),
                _button(
                  '選択ページを抽出',
                  Icons.file_download_outlined,
                  hasSelection
                      ? () => _run(() async {
                          final options = await askPdfSaveOptions(
                            context,
                            '抽出_${widget.title}',
                          );
                          if (options != null && mounted) {
                            await widget.onExtract(selected, options);
                          }
                        })
                      : null,
                ),
                PopupMenuButton<_PageAction>(
                  tooltip: 'ページ操作',
                  enabled: !_busy,
                  onSelected: (action) => _run(() => _edit(action, selected)),
                  itemBuilder: (_) => [
                    PopupMenuItem(
                      value: _PageAction.duplicate,
                      enabled: hasSelection,
                      child: const Text('複製'),
                    ),
                    PopupMenuItem(
                      value: _PageAction.split,
                      enabled: widget.onSplit != null,
                      child: const Text('分割…'),
                    ),
                    PopupMenuItem(
                      value: _PageAction.crop,
                      enabled: hasSelection && widget.onCrop != null,
                      child: const Text('トリミング…'),
                    ),
                    PopupMenuItem(
                      value: _PageAction.resize,
                      enabled: hasSelection,
                      child: const Text('ページサイズ…'),
                    ),
                    PopupMenuItem(
                      value: _PageAction.pageNumbers,
                      enabled: _history.pages.isNotEmpty,
                      child: const Text('ページ番号…'),
                    ),
                    PopupMenuItem(
                      value: _PageAction.watermark,
                      enabled: _history.pages.isNotEmpty,
                      child: const Text('透かし…'),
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
                      ? '白紙'
                      : '元のページ ${page.original! + 1}';
                  return ListTile(
                    key: ValueKey('organizer-page-${page.id}'),
                    selected: _history.isSelected(page.id),
                    onTap: _busy
                        ? null
                        : () => setState(() {
                            _history.toggle(page.id);
                          }),
                    leading: Checkbox(
                      semanticLabel: '${index + 1} ページを選択',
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
                        Expanded(child: Text('${index + 1} ページ\n$label')),
                      ],
                    ),
                    trailing: ReorderableDragStartListener(
                      key: ValueKey('organizer-drag-${page.id}'),
                      index: index,
                      enabled: !_busy,
                      child: const Padding(
                        padding: EdgeInsets.all(12),
                        child: Icon(Icons.drag_handle, semanticLabel: '並べ替え'),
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
