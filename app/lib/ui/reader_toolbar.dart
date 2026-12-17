import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../bookmarks/bookmark_dialog.dart';
import '../bookmarks/bookmark_repository.dart';
import '../bookmarks/bookmarks_page.dart';
import '../home/reader_toolbar_customize_page.dart';
import '../home/reader_toolbar_layout.dart';
import '../home/settings_store.dart';
import '../l10n/app_localizations.dart';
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
  ocr,
  single(PageLayoutMode.single),
  spread(PageLayoutMode.spread),
  spreadCover(PageLayoutMode.spreadCover),
  leftToRight(null, BindingDirection.leftToRight),
  rightToLeft(null, BindingDirection.rightToLeft),
  jump,
  search,
  outline,
  thumbnails,
  organize,
  customizeToolbar;

  const _ReaderMenuAction([this.pageLayout, this.bindingDirection]);

  final PageLayoutMode? pageLayout;
  final BindingDirection? bindingDirection;
}

/// Viewer actions expose only data and callbacks to the toolbar.
abstract interface class ReaderActions implements Listenable {
  int get page;
  int get pageCount;
  Future<void> goToPage(int page);
  String matchCount(AppLocalizations l10n);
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
    this.onOcr,
    this.pageLayout = PageLayoutMode.single,
    this.onPageLayoutChanged,
    this.bindingDirection = BindingDirection.leftToRight,
    this.onBindingDirectionChanged,
    this.printDocument,
    this.printService = const PdfPrintService(),
    this.shareDocument,
    this.shareService = const PdfShareService(),
    this.toolbarLayout = ReaderToolbarLayout.defaults,
    this.settings,
    this.onToolbarLayoutChanged,
    this.onOrganize,
    this.onThumbnails,
  });

  final ReaderActions reader;
  final VoidCallback? onAnnotations;
  final VoidCallback? onForms;
  final VoidCallback? onOcr;
  final PageLayoutMode pageLayout;
  final ValueChanged<PageLayoutMode>? onPageLayoutChanged;
  final BindingDirection bindingDirection;
  final ValueChanged<BindingDirection>? onBindingDirectionChanged;
  final ({BookmarkRepository repository, String docKey})? bookmarks;
  final PrintDocumentSource? printDocument;
  final PdfPrintService printService;
  final ShareDocumentSource? shareDocument;
  final PdfShareService shareService;
  final ReaderToolbarLayout toolbarLayout;
  final SettingsStore? settings;
  final ValueChanged<ReaderToolbarLayout>? onToolbarLayoutChanged;
  final VoidCallback? onOrganize;

  /// Shows the page thumbnails elsewhere (the workspace's side menu)
  /// instead of the bottom sheet.
  final VoidCallback? onThumbnails;

  @override
  State<ReaderToolbar> createState() => _ReaderToolbarState();
}

class _ReaderToolbarState extends State<ReaderToolbar> {
  AppLocalizations get l10n => AppLocalizations.of(context);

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
      onSaveError: () => _bookmarkNotice(l10n.addBookmarkFailed),
    );
    if (id != null) {
      _bookmarkNotice(l10n.bookmarkAdded);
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
      _bookmarkNotice(l10n.openBookmarkPageFailed);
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
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(error.userMessage(AppLocalizations.of(context))),
        ),
      );
    } catch (error) {
      debugPrint('PDFの印刷: $error');
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(l10n.printPdfFailed)));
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
        title: Text(l10n.confirmProtectedPdfShare),
        content: Text(l10n.protectedPdfShareDetails),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(l10n.shareAction),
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
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(error.userMessage(AppLocalizations.of(context))),
        ),
      );
    } catch (error) {
      debugPrint('PDFの共有: $error');
      if (!mounted) {
        return;
      }
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(l10n.sharePdfFailed)));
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
                return Center(child: Text(l10n.outlineLoadFailed));
              }
              final entries = snapshot.data;
              if (entries == null) {
                return const Center(child: CircularProgressIndicator());
              }
              if (entries.isEmpty) {
                return Center(child: Text(l10n.noOutline));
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
    if (widget.onThumbnails case final show?) {
      show();
      return;
    }
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (context) => FractionallySizedBox(
        heightFactor: 0.75,
        child: SafeArea(
          child: ReaderThumbnailGrid(
            reader: _reader,
            onSelected: (page) {
              Navigator.pop(context);
              _reader.goToPage(page);
            },
          ),
        ),
      ),
    );
  }

  Future<void> _customizeToolbar() async {
    final settings = widget.settings;
    if (settings == null) return;
    final ReaderToolbarLayout layout;
    try {
      layout = await settings.loadReaderToolbarLayout();
    } catch (error) {
      debugPrint('reader toolbar settings: $error');
      if (mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(
          SnackBar(content: Text(l10n.loadToolbarSettingsFailed)),
        );
      }
      return;
    }
    if (!mounted) return;
    widget.onToolbarLayoutChanged?.call(layout);
    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => ReaderToolbarCustomizePage(
          initial: layout,
          settings: settings,
          onChanged: (next) => widget.onToolbarLayoutChanged?.call(next),
        ),
      ),
    );
  }

  bool get _isDefaultLayout {
    final layout = widget.toolbarLayout;
    final defaults = ReaderToolbarLayout.defaults;
    if (layout.items.length != defaults.items.length ||
        layout.visibleItems.length != defaults.visibleItems.length) {
      return false;
    }
    for (var index = 0; index < defaults.items.length; index++) {
      if (layout.items[index] != defaults.items[index]) return false;
    }
    return layout.visibleItems.containsAll(defaults.visibleItems);
  }

  bool _isAvailable(ReaderToolbarItem item) => switch (item) {
    ReaderToolbarItem.page ||
    ReaderToolbarItem.search ||
    ReaderToolbarItem.outline ||
    ReaderToolbarItem.thumbnails => true,
    ReaderToolbarItem.bookmarkAdd ||
    ReaderToolbarItem.bookmarks => widget.bookmarks != null,
    ReaderToolbarItem.annotations => widget.onAnnotations != null,
    ReaderToolbarItem.forms => widget.onForms != null,
    ReaderToolbarItem.organize => widget.onOrganize != null,
    ReaderToolbarItem.print => widget.printDocument != null,
    ReaderToolbarItem.share => widget.shareDocument != null,
    ReaderToolbarItem.pageLayout => widget.onPageLayoutChanged != null,
    ReaderToolbarItem.bindingDirection =>
      widget.onBindingDirectionChanged != null &&
          widget.pageLayout != PageLayoutMode.single,
  };

  void _selectMenuAction(_ReaderMenuAction action) {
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
        widget.onPageLayoutChanged?.call(action.pageLayout!);
      case _ReaderMenuAction.leftToRight:
      case _ReaderMenuAction.rightToLeft:
        widget.onBindingDirectionChanged?.call(action.bindingDirection!);
      case _ReaderMenuAction.jump:
        unawaited(_jump());
      case _ReaderMenuAction.search:
        setState(() => _searchOpen = !_searchOpen);
        if (!_searchOpen) _reader.search('');
      case _ReaderMenuAction.outline:
        _outline();
      case _ReaderMenuAction.thumbnails:
        _thumbnails();
      case _ReaderMenuAction.ocr:
        widget.onOcr?.call();
      case _ReaderMenuAction.organize:
        widget.onOrganize?.call();
      case _ReaderMenuAction.customizeToolbar:
        unawaited(_customizeToolbar());
    }
  }

  List<PopupMenuEntry<_ReaderMenuAction>> _menuEntries(
    List<ReaderToolbarItem> overflow,
  ) {
    final entries = <PopupMenuEntry<_ReaderMenuAction>>[];
    final items = [...overflow];
    if (_isDefaultLayout) {
      const menuOrder = [
        ReaderToolbarItem.pageLayout,
        ReaderToolbarItem.bindingDirection,
        ReaderToolbarItem.annotations,
        ReaderToolbarItem.forms,
        ReaderToolbarItem.organize,
        ReaderToolbarItem.print,
        ReaderToolbarItem.share,
        ReaderToolbarItem.bookmarkAdd,
        ReaderToolbarItem.bookmarks,
        ReaderToolbarItem.page,
        ReaderToolbarItem.search,
        ReaderToolbarItem.outline,
        ReaderToolbarItem.thumbnails,
      ];
      items.sort(
        (left, right) =>
            menuOrder.indexOf(left).compareTo(menuOrder.indexOf(right)),
      );
    }
    for (final item in items) {
      switch (item) {
        case ReaderToolbarItem.page:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.jump,
              child: Text(l10n.goToPage),
            ),
          );
        case ReaderToolbarItem.search:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.search,
              child: Text(_searchOpen ? l10n.closeSearch : l10n.textSearch),
            ),
          );
        case ReaderToolbarItem.outline:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.outline,
              child: Text(l10n.outline),
            ),
          );
        case ReaderToolbarItem.thumbnails:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.thumbnails,
              child: Text(l10n.thumbnails),
            ),
          );
        case ReaderToolbarItem.bookmarkAdd:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.addBookmark,
              child: Text(l10n.addBookmark),
            ),
          );
        case ReaderToolbarItem.bookmarks:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.bookmarks,
              child: Text(l10n.bookmarks),
            ),
          );
        case ReaderToolbarItem.annotations:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.annotations,
              child: Text(l10n.annotations),
            ),
          );
        case ReaderToolbarItem.forms:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.forms,
              child: Text(l10n.formFilling),
            ),
          );
        case ReaderToolbarItem.organize:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.organize,
              child: Text(l10n.organizePages),
            ),
          );
        case ReaderToolbarItem.print:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.print,
              child: Text(l10n.print),
            ),
          );
        case ReaderToolbarItem.share:
          entries.add(
            PopupMenuItem(
              value: _ReaderMenuAction.share,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.ios_share, size: 20),
                  const SizedBox(width: 8),
                  Text(l10n.share),
                ],
              ),
            ),
          );
        case ReaderToolbarItem.pageLayout:
          for (final mode in PageLayoutMode.values) {
            entries.add(
              CheckedPopupMenuItem(
                value: switch (mode) {
                  PageLayoutMode.single => _ReaderMenuAction.single,
                  PageLayoutMode.spread => _ReaderMenuAction.spread,
                  PageLayoutMode.spreadCover => _ReaderMenuAction.spreadCover,
                },
                checked: mode == widget.pageLayout,
                child: Text(
                  l10n.pageLayoutSetting(pageLayoutLabel(l10n, mode)),
                ),
              ),
            );
          }
        case ReaderToolbarItem.bindingDirection:
          for (final direction in BindingDirection.values) {
            entries.add(
              CheckedPopupMenuItem(
                value: direction == BindingDirection.leftToRight
                    ? _ReaderMenuAction.leftToRight
                    : _ReaderMenuAction.rightToLeft,
                checked: direction == widget.bindingDirection,
                child: Text(
                  l10n.bindingDirectionSetting(
                    bindingDirectionLabel(l10n, direction),
                  ),
                ),
              ),
            );
          }
      }
    }
    if (widget.onOcr != null) {
      entries.add(
        PopupMenuItem(
          value: _ReaderMenuAction.ocr,
          child: Text(l10n.recognizeText),
        ),
      );
    }
    if (widget.settings != null) {
      entries.add(
        PopupMenuItem(
          value: _ReaderMenuAction.customizeToolbar,
          child: Text(l10n.customizeToolbar),
        ),
      );
    }
    return entries;
  }

  Widget _toolbarAction(ReaderToolbarItem item, double pageWidth) {
    switch (item) {
      case ReaderToolbarItem.page:
        return SizedBox(
          width: pageWidth,
          child: Tooltip(
            message: l10n.goToPage,
            child: TextButton(
              style: TextButton.styleFrom(
                padding: const EdgeInsets.symmetric(horizontal: 12),
              ),
              onPressed: _jump,
              child: Text(
                l10n.counter(_reader.page, _reader.pageCount),
                semanticsLabel: l10n.readerPageOfTotal(
                  _reader.pageCount,
                  _reader.page,
                ),
                maxLines: 1,
              ),
            ),
          ),
        );
      case ReaderToolbarItem.pageLayout:
        return PopupMenuButton<_ReaderMenuAction>(
          tooltip: l10n.displayMode,
          onSelected: _selectMenuAction,
          icon: const Icon(Icons.view_agenda_outlined),
          itemBuilder: (_) => [
            for (final mode in PageLayoutMode.values)
              CheckedPopupMenuItem(
                value: switch (mode) {
                  PageLayoutMode.single => _ReaderMenuAction.single,
                  PageLayoutMode.spread => _ReaderMenuAction.spread,
                  PageLayoutMode.spreadCover => _ReaderMenuAction.spreadCover,
                },
                checked: mode == widget.pageLayout,
                child: Text(pageLayoutLabel(l10n, mode)),
              ),
          ],
        );
      case ReaderToolbarItem.bindingDirection:
        return PopupMenuButton<_ReaderMenuAction>(
          tooltip: l10n.bindingDirection,
          onSelected: _selectMenuAction,
          icon: const Icon(Icons.menu_book_outlined),
          itemBuilder: (_) => [
            for (final direction in BindingDirection.values)
              CheckedPopupMenuItem(
                value: direction == BindingDirection.leftToRight
                    ? _ReaderMenuAction.leftToRight
                    : _ReaderMenuAction.rightToLeft,
                checked: direction == widget.bindingDirection,
                child: Text(bindingDirectionLabel(l10n, direction)),
              ),
          ],
        );
      default:
        final (tooltip, icon) = switch (item) {
          ReaderToolbarItem.search => (
            _searchOpen ? l10n.closeSearch : l10n.textSearch,
            _searchOpen ? Icons.close : Icons.search,
          ),
          ReaderToolbarItem.outline => (l10n.outline, Icons.list),
          ReaderToolbarItem.thumbnails => (l10n.thumbnails, Icons.grid_view),
          ReaderToolbarItem.bookmarkAdd => (
            l10n.addBookmark,
            Icons.bookmark_add_outlined,
          ),
          ReaderToolbarItem.bookmarks => (
            l10n.bookmarks,
            Icons.bookmarks_outlined,
          ),
          ReaderToolbarItem.annotations => (l10n.annotations, Icons.edit_note),
          ReaderToolbarItem.forms => (
            l10n.formFilling,
            Icons.assignment_outlined,
          ),
          ReaderToolbarItem.organize => (
            l10n.organizePages,
            Icons.edit_outlined,
          ),
          ReaderToolbarItem.print => (l10n.print, Icons.print_outlined),
          ReaderToolbarItem.share => (l10n.share, Icons.ios_share),
          _ => throw StateError('Unsupported toolbar item: $item'),
        };
        return IconButton(
          tooltip: tooltip,
          icon: Icon(icon),
          onPressed: switch (item) {
            ReaderToolbarItem.search => () {
              setState(() => _searchOpen = !_searchOpen);
              if (!_searchOpen) _reader.search('');
            },
            ReaderToolbarItem.outline => _outline,
            ReaderToolbarItem.thumbnails => _thumbnails,
            ReaderToolbarItem.bookmarkAdd => _addBookmark,
            ReaderToolbarItem.bookmarks => _showBookmarks,
            ReaderToolbarItem.annotations => widget.onAnnotations,
            ReaderToolbarItem.forms => widget.onForms,
            ReaderToolbarItem.organize => widget.onOrganize,
            ReaderToolbarItem.print => _printing || _sharing ? null : _print,
            ReaderToolbarItem.share => _printing || _sharing ? null : _share,
            _ => null,
          },
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _reader,
      builder: (context, _) {
        if (_reader.pageCount == 0) {
          return const SizedBox.shrink();
        }
        final available = widget.toolbarLayout.items
            .where(_isAvailable)
            .toList();
        return Column(
          children: [
            SizedBox(
              height: 48,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final textStyle = Theme.of(context).textTheme.labelLarge;
                  final pageLabel = TextPainter(
                    text: TextSpan(
                      text: l10n.counter(_reader.page, _reader.pageCount),
                      style: textStyle,
                    ),
                    textDirection: Directionality.of(context),
                    textScaler: MediaQuery.textScalerOf(context),
                  )..layout();
                  // Include the button padding on both sides of the page count.
                  final labelWidth = pageLabel.width + 24;
                  pageLabel.dispose();
                  final pageWidth = labelWidth < 96
                      ? 96.0
                      : labelWidth.ceilToDouble();
                  final narrowBookmarks = constraints.maxWidth < 400;
                  final visible = available.where((item) {
                    if (!widget.toolbarLayout.visibleItems.contains(item)) {
                      return false;
                    }
                    return !(narrowBookmarks &&
                        (item == ReaderToolbarItem.bookmarkAdd ||
                            item == ReaderToolbarItem.bookmarks));
                  }).toList();
                  final hidden = available
                      .where((item) => !visible.contains(item))
                      .toList();
                  final visibleWidth = visible.fold<double>(
                    0,
                    (width, item) =>
                        width +
                        (item == ReaderToolbarItem.page ? pageWidth : 48),
                  );
                  final needsMenu =
                      widget.settings != null ||
                      widget.onOcr != null ||
                      hidden.isNotEmpty ||
                      visibleWidth > constraints.maxWidth;
                  var remaining = constraints.maxWidth - (needsMenu ? 48 : 0);
                  // The page number stays in the bar whenever it fits at all;
                  // the other actions fill the rest in order.
                  final keepPage =
                      visible.contains(ReaderToolbarItem.page) &&
                      remaining >= pageWidth;
                  if (keepPage) remaining -= pageWidth;
                  final shown = <ReaderToolbarItem>[];
                  var full = false;
                  for (final item in visible) {
                    if (item == ReaderToolbarItem.page) {
                      if (keepPage) shown.add(item);
                      continue;
                    }
                    if (full || remaining < 48) {
                      full = true;
                      continue;
                    }
                    remaining -= 48;
                    shown.add(item);
                  }
                  final overflow = [
                    ...hidden,
                    ...visible.where((item) => !shown.contains(item)),
                  ];
                  final showMenu = needsMenu || overflow.isNotEmpty;
                  return Row(
                    children: [
                      for (final item in shown) _toolbarAction(item, pageWidth),
                      if (showMenu)
                        PopupMenuButton<_ReaderMenuAction>(
                          key: _menuButtonKey,
                          enabled: !_printing && !_sharing,
                          tooltip: l10n.readerMenu,
                          onSelected: _selectMenuAction,
                          itemBuilder: (_) => _menuEntries(overflow),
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
                      decoration: InputDecoration(
                        isDense: true,
                        labelText: l10n.searchPdf,
                      ),
                      onChanged: _reader.search,
                      onSubmitted: _reader.search,
                    ),
                    SizedBox(
                      height: 48,
                      child: ListView(
                        scrollDirection: Axis.horizontal,
                        children: [
                          Center(
                            child: Semantics(
                              liveRegion: true,
                              child: Text(_reader.matchCount(l10n)),
                            ),
                          ),
                          IconButton(
                            tooltip: l10n.previousMatch,
                            onPressed: !_reader.hasMatches
                                ? null
                                : () => _reader.moveMatch(forward: false),
                            icon: const Icon(Icons.keyboard_arrow_up),
                          ),
                          IconButton(
                            tooltip: l10n.nextMatch,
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
  AppLocalizations get l10n => AppLocalizations.of(context);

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
      title: Text(l10n.goToPage),
      content: Form(
        key: _form,
        child: TextFormField(
          autofocus: true,
          initialValue: '${widget.current}',
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          decoration: InputDecoration(
            labelText: l10n.pageNumberRange(widget.count),
          ),
          validator: (value) {
            final page = int.tryParse(value ?? '');
            if (page == null || page < 1 || page > widget.count) {
              return l10n.pageNumberOutOfRange;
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
          child: Text(l10n.cancel),
        ),
        FilledButton(onPressed: _submit, child: Text(l10n.go)),
      ],
    );
  }
}

/// Page thumbnails of [reader]; the current page is selected.
class ReaderThumbnailGrid extends StatelessWidget {
  const ReaderThumbnailGrid({
    super.key,
    required this.reader,
    required this.onSelected,
  });

  final ReaderActions reader;
  final ValueChanged<int> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final current = reader.page;
    return GridView.builder(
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
      itemCount: reader.pageCount,
      itemBuilder: (context, index) {
        final page = index + 1;
        final selected = page == current;
        return Semantics(
          selected: selected,
          button: true,
          label: l10n.readerPageNumber(page),
          child: Material(
            color: selected
                ? Theme.of(context).colorScheme.primaryContainer
                : Theme.of(context).colorScheme.surfaceContainer,
            borderRadius: BorderRadius.circular(8),
            child: InkWell(
              onTap: () => onSelected(page),
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Column(
                  children: [
                    Expanded(
                      child: ExcludeSemantics(child: reader.thumbnail(page)),
                    ),
                    ExcludeSemantics(child: Text(l10n.plainCount(page))),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
