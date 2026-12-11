import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../bookmarks/bookmark_dialog.dart';
import '../bookmarks/bookmark_repository.dart';
import '../bookmarks/bookmarks_page.dart';
import '../home/settings_store.dart';
import '../print/pdf_printer.dart';
import '../share/pdf_sharer.dart';
import 'page_layout.dart';

enum _ReaderMenuAction {
  print,
  share,
  addBookmark,
  bookmarks,
  annotations,
  forms,
  single(PageLayoutMode.single),
  spread(PageLayoutMode.spread),
  spreadCover(PageLayoutMode.spreadCover),
  leftToRight(null, BindingDirection.leftToRight),
  rightToLeft(null, BindingDirection.rightToLeft);

  const _ReaderMenuAction([this.pageLayout, this.bindingDirection]);

  final PageLayoutMode? pageLayout;
  final BindingDirection? bindingDirection;
}

/// Viewer actions expose only data and callbacks to the toolbar.
abstract interface class ReaderActions implements Listenable {
  int get page;
  int get pageCount;
  Future<void> goToPage(int page);
  String get matchCount;
  bool get hasMatches;
  void search(String query);
  Future<void> moveMatch({required bool forward});
  Future<List<ReaderOutlineEntry>> loadOutline();
  Widget thumbnail(int page);
}

class ReaderOutlineEntry {
  const ReaderOutlineEntry(this.title, this.children, {this.navigate});

  final String title;
  final List<ReaderOutlineEntry> children;
  final VoidCallback? navigate;
}

class ReaderToolbar extends StatefulWidget {
  const ReaderToolbar({
    super.key,
    required this.reader,
    this.bookmarks,
    this.onAnnotations,
    this.onForms,
    this.pageLayout = PageLayoutMode.single,
    this.onPageLayoutChanged,
    this.bindingDirection = BindingDirection.leftToRight,
    this.onBindingDirectionChanged,
    this.printDocument,
    this.printService = const PdfPrintService(),
    this.shareDocument,
    this.shareService = const PdfShareService(),
  });

  final ReaderActions reader;
  final VoidCallback? onAnnotations;
  final VoidCallback? onForms;
  final PageLayoutMode pageLayout;
  final ValueChanged<PageLayoutMode>? onPageLayoutChanged;
  final BindingDirection bindingDirection;
  final ValueChanged<BindingDirection>? onBindingDirectionChanged;
  final ({BookmarkRepository repository, String docKey})? bookmarks;
  final PrintDocumentSource? printDocument;
  final PdfPrintService printService;
  final ShareDocumentSource? shareDocument;
  final PdfShareService shareService;

  @override
  State<ReaderToolbar> createState() => _ReaderToolbarState();
}

class _ReaderToolbarState extends State<ReaderToolbar> {
  final _menuButtonKey = GlobalKey();
  bool _searchOpen = false;
  bool _printing = false;
  bool _sharing = false;

  ReaderActions get _reader => widget.reader;

  Future<void> _addBookmark() async {
    final bookmarks = widget.bookmarks!;
    final id = await showAddBookmarkDialog(
      context: context,
      repository: bookmarks.repository,
      docKey: bookmarks.docKey,
      page: _reader.page,
      onSaveError: () => _bookmarkNotice('しおりを追加できませんでした。'),
    );
    if (id != null) {
      _bookmarkNotice('しおりを追加しました');
    }
  }

  void _bookmarkNotice(String message) {
    if (mounted) {
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(message)));
    }
  }

  Future<void> _showBookmarks() async {
    final bookmarks = widget.bookmarks!;
    final reader = _reader;
    final page = await Navigator.of(context).push<int>(
      MaterialPageRoute<int>(
        builder: (pageContext) => BookmarksPage(
          repository: bookmarks.repository,
          docKey: bookmarks.docKey,
          onOpen: (bookmark) async {
            Navigator.of(pageContext).pop(bookmark.page);
          },
        ),
      ),
    );
    if (!mounted || page == null || !identical(reader, _reader)) {
      return;
    }
    try {
      await reader.goToPage(page);
    } catch (_) {
      _bookmarkNotice('しおりのページを開けませんでした。');
    }
  }

  @override
  void dispose() {
    final reader = _reader;
    if (_searchOpen) {
      scheduleMicrotask(() => reader.search(''));
    }
    super.dispose();
  }

  Future<void> _print() async {
    final source = widget.printDocument;
    if (source == null || _printing || _sharing) {
      return;
    }
    setState(() {
      _printing = true;
    });
    try {
      await widget.printService.printDocument(source);
    } on PdfPrintException catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(error.userMessage)));
    } catch (error) {
      debugPrint('PDFの印刷: $error');
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('PDFを印刷できませんでした。')));
    } finally {
      if (mounted) {
        setState(() {
          _printing = false;
        });
      }
    }
  }

  Rect? _shareOriginBounds() {
    final renderObject = _menuButtonKey.currentContext?.findRenderObject();
    if (renderObject is RenderBox && renderObject.hasSize) {
      final origin = renderObject.localToGlobal(Offset.zero);
      final rect = origin & renderObject.size;
      if (!rect.isEmpty) {
        return rect;
      }
    }
    return null;
  }

  Future<bool> _confirmSharePasswordProtected() async {
    if (!mounted) {
      return false;
    }
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('パスワード付きPDFを共有しますか？'),
        content: const Text(
          'このPDFはパスワードで保護されています。'
          '元のファイルのまま（暗号化された状態）で共有されるため、受け手も開く際にパスワードが必要です。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('キャンセル'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('共有する'),
          ),
        ],
      ),
    );
    return confirmed == true;
  }

  Future<void> _share() async {
    final source = widget.shareDocument;
    if (source == null || _sharing || _printing) {
      return;
    }
    final bounds = _shareOriginBounds();
    setState(() {
      _sharing = true;
    });
    try {
      await widget.shareService.shareDocument(
        source,
        confirmPasswordProtected: _confirmSharePasswordProtected,
        bounds: bounds,
      );
    } on PdfShareException catch (error) {
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(error.userMessage)));
    } catch (error) {
      debugPrint('PDFの共有: $error');
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(const SnackBar(content: Text('PDFを共有できませんでした。')));
    } finally {
      if (mounted) {
        setState(() {
          _sharing = false;
        });
      }
    }
  }

  Future<void> _jump() async {
    final page = await showDialog<int>(
      context: context,
      builder: (_) =>
          _PageJumpDialog(current: _reader.page, count: _reader.pageCount),
    );
    if (mounted && page != null) {
      await _reader.goToPage(page);
    }
  }

  void _outline() {
    final outline = _reader.loadOutline();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.65,
        child: SafeArea(
          child: FutureBuilder(
            future: outline,
            builder: (context, snapshot) {
              if (snapshot.hasError) {
                return const Center(child: Text('目次を読み込めませんでした'));
              }
              final entries = snapshot.data;
              if (entries == null) {
                return const Center(child: CircularProgressIndicator());
              }
              if (entries.isEmpty) {
                return const Center(child: Text('目次はありません'));
              }
              final rows = <(ReaderOutlineEntry, int)>[];
              void add(List<ReaderOutlineEntry> nodes, int depth) {
                for (final node in nodes) {
                  rows.add((node, depth));
                  add(node.children, depth + 1);
                }
              }

              add(entries, 0);
              return ListView.builder(
                itemCount: rows.length,
                itemBuilder: (context, index) {
                  final (node, depth) = rows[index];
                  return ListTile(
                    contentPadding: EdgeInsetsDirectional.only(
                      start: 16 + depth.clamp(0, 8) * 16.0,
                      end: 16,
                    ),
                    title: Text(node.title),
                    onTap: node.navigate == null
                        ? null
                        : () {
                            Navigator.pop(context);
                            node.navigate!();
                          },
                  );
                },
              );
            },
          ),
        ),
      ),
    );
  }

  void _thumbnails() {
    final current = _reader.page;
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.75,
        child: SafeArea(
          child: GridView.builder(
            key: const Key('reader-thumbnails'),
            padding: const EdgeInsets.all(12),
            scrollCacheExtent: const ScrollCacheExtent.pixels(0),
            addAutomaticKeepAlives: false,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 144,
              mainAxisExtent: 152,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
            ),
            itemCount: _reader.pageCount,
            itemBuilder: (context, index) {
              final page = index + 1;
              final selected = page == current;
              return Semantics(
                selected: selected,
                button: true,
                label: '$pageページ',
                child: Material(
                  color: selected
                      ? Theme.of(context).colorScheme.primaryContainer
                      : Theme.of(context).colorScheme.surfaceContainer,
                  borderRadius: BorderRadius.circular(8),
                  child: InkWell(
                    onTap: () {
                      Navigator.pop(context);
                      _reader.goToPage(page);
                    },
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Column(
                        children: [
                          Expanded(child: _reader.thumbnail(page)),
                          Text('$page'),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _reader,
      builder: (context, _) {
        if (_reader.pageCount == 0) {
          return const SizedBox.shrink();
        }
        return Column(
          children: [
            SizedBox(
              height: 48,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final hasBookmarks = widget.bookmarks != null;
                  final bookmarksInMenu =
                      hasBookmarks && constraints.maxWidth < 400;
                  return ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      TextButton(
                        onPressed: _jump,
                        child: Text('${_reader.page} / ${_reader.pageCount}'),
                      ),
                      IconButton(
                        tooltip: _searchOpen ? '検索を閉じる' : 'テキスト検索',
                        icon: Icon(_searchOpen ? Icons.close : Icons.search),
                        onPressed: () {
                          setState(() {
                            _searchOpen = !_searchOpen;
                          });
                          if (!_searchOpen) {
                            _reader.search('');
                          }
                        },
                      ),
                      IconButton(
                        tooltip: '目次',
                        onPressed: _outline,
                        icon: const Icon(Icons.list),
                      ),
                      IconButton(
                        tooltip: 'サムネイル',
                        onPressed: _thumbnails,
                        icon: const Icon(Icons.grid_view),
                      ),
                      if (hasBookmarks && !bookmarksInMenu) ...[
                        IconButton(
                          tooltip: 'しおりを追加',
                          onPressed: _addBookmark,
                          icon: const Icon(Icons.bookmark_add_outlined),
                        ),
                        IconButton(
                          tooltip: 'しおり一覧',
                          onPressed: _showBookmarks,
                          icon: const Icon(Icons.bookmarks_outlined),
                        ),
                      ],
                      if (widget.printDocument != null ||
                          widget.shareDocument != null ||
                          bookmarksInMenu ||
                          widget.onAnnotations != null ||
                          widget.onForms != null ||
                          widget.onPageLayoutChanged != null ||
                          (widget.onBindingDirectionChanged != null &&
                              widget.pageLayout != PageLayoutMode.single))
                        PopupMenuButton<_ReaderMenuAction>(
                          key: _menuButtonKey,
                          enabled: !_printing && !_sharing,
                          tooltip: 'リーダーメニュー',
                          onSelected: (action) {
                            switch (action) {
                              case _ReaderMenuAction.print:
                                unawaited(_print());
                              case _ReaderMenuAction.share:
                                unawaited(_share());
                              case _ReaderMenuAction.addBookmark:
                                unawaited(_addBookmark());
                              case _ReaderMenuAction.bookmarks:
                                unawaited(_showBookmarks());
                              case _ReaderMenuAction.annotations:
                                widget.onAnnotations?.call();
                              case _ReaderMenuAction.forms:
                                widget.onForms?.call();
                              case _ReaderMenuAction.single:
                              case _ReaderMenuAction.spread:
                              case _ReaderMenuAction.spreadCover:
                                widget.onPageLayoutChanged?.call(
                                  action.pageLayout!,
                                );
                              case _ReaderMenuAction.leftToRight:
                              case _ReaderMenuAction.rightToLeft:
                                widget.onBindingDirectionChanged?.call(
                                  action.bindingDirection!,
                                );
                            }
                          },
                          itemBuilder: (_) => [
                            if (widget.onPageLayoutChanged != null)
                              for (final action in _ReaderMenuAction.values)
                                if (action.pageLayout case final mode?)
                                  CheckedPopupMenuItem(
                                    value: action,
                                    checked: mode == widget.pageLayout,
                                    child: Text('表示: ${pageLayoutLabel(mode)}'),
                                  ),
                            if (widget.onBindingDirectionChanged != null &&
                                widget.pageLayout != PageLayoutMode.single)
                              for (final action in _ReaderMenuAction.values)
                                if (action.bindingDirection
                                    case final direction?)
                                  CheckedPopupMenuItem(
                                    value: action,
                                    checked:
                                        direction == widget.bindingDirection,
                                    child: Text(
                                      '綴じ方向: ${bindingDirectionLabel(direction)}',
                                    ),
                                  ),
                            if (widget.onAnnotations != null)
                              const PopupMenuItem(
                                value: _ReaderMenuAction.annotations,
                                child: Text('注釈'),
                              ),
                            if (widget.onForms != null)
                              const PopupMenuItem(
                                value: _ReaderMenuAction.forms,
                                child: Text('フォーム入力'),
                              ),
                            if (widget.printDocument != null)
                              const PopupMenuItem(
                                value: _ReaderMenuAction.print,
                                child: Text('印刷'),
                              ),
                            if (widget.shareDocument != null)
                              const PopupMenuItem(
                                value: _ReaderMenuAction.share,
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.ios_share, size: 20),
                                    SizedBox(width: 8),
                                    Text('共有'),
                                  ],
                                ),
                              ),
                            if (bookmarksInMenu) ...const [
                              PopupMenuItem(
                                value: _ReaderMenuAction.addBookmark,
                                child: Text('しおりを追加'),
                              ),
                              PopupMenuItem(
                                value: _ReaderMenuAction.bookmarks,
                                child: Text('しおり一覧'),
                              ),
                            ],
                          ],
                        ),
                    ],
                  );
                },
              ),
            ),
            if (_searchOpen)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Column(
                  children: [
                    TextField(
                      autofocus: true,
                      textInputAction: TextInputAction.search,
                      decoration: const InputDecoration(
                        isDense: true,
                        hintText: 'PDF内を検索',
                      ),
                      onChanged: _reader.search,
                      onSubmitted: _reader.search,
                    ),
                    SizedBox(
                      height: 40,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Center(child: Text(_reader.matchCount)),
                          IconButton(
                            tooltip: '前の一致',
                            onPressed: !_reader.hasMatches
                                ? null
                                : () => _reader.moveMatch(forward: false),
                            icon: const Icon(Icons.keyboard_arrow_up),
                          ),
                          IconButton(
                            tooltip: '次の一致',
                            onPressed: !_reader.hasMatches
                                ? null
                                : () => _reader.moveMatch(forward: true),
                            icon: const Icon(Icons.keyboard_arrow_down),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
          ],
        );
      },
    );
  }
}

class _PageJumpDialog extends StatefulWidget {
  const _PageJumpDialog({required this.current, required this.count});

  final int current;
  final int count;

  @override
  State<_PageJumpDialog> createState() => _PageJumpDialogState();
}

class _PageJumpDialogState extends State<_PageJumpDialog> {
  final _form = GlobalKey<FormState>();
  int? _page;

  void _submit() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, _page);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('ページに移動'),
      content: Form(
        key: _form,
        child: TextFormField(
          autofocus: true,
          initialValue: '${widget.current}',
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(labelText: 'ページ番号（1〜${widget.count}）'),
          validator: (value) {
            final page = int.tryParse(value ?? '');
            if (page == null || page < 1 || page > widget.count) {
              return 'ページ番号が範囲外です';
            }
            _page = page;
            return null;
          },
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('キャンセル'),
        ),
        FilledButton(onPressed: _submit, child: const Text('移動')),
      ],
    );
  }
}
