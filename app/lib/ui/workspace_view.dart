import 'dart:math' as math;

import 'package:material_ui/material_ui.dart' hide Split;
import 'package:pdfrx/pdfrx.dart';

import '../documents/workspace_documents.dart';
import '../workspace/workspace.dart';

/// タブ・分割・フローティングを表示するワークスペース画面（P03/P04 の試作）。
/// この画面には広告を表示しない（D-002）。
class WorkspacePage extends StatefulWidget {
  const WorkspacePage({
    super.key,
    required this.initial,
    required this.ids,
    required this.documents,
    required this.onChanged,
  });

  final Workspace initial;
  final IdGen ids;
  final WorkspaceDocuments documents;
  final ValueChanged<Workspace> onChanged;

  @override
  State<WorkspacePage> createState() => _WorkspacePageState();
}

class _WorkspacePageState extends State<WorkspacePage> {
  late Workspace _w = widget.initial;

  void _set(Workspace w) {
    setState(() => _w = w);
    widget.onChanged(w);
  }

  void _addViews(Workspace next) {
    final existing = _w.allViews.map((view) => view.id).toSet();
    for (final view in next.allViews) {
      if (!existing.contains(view.id)) widget.documents.addShared(view);
    }
    _set(next);
  }

  Future<void> _close(ViewState view) async {
    final next = _w.closeView(view.id);
    final closing = widget.documents.close(
      view,
      last: !next.openDocumentKeys.contains(view.documentKey),
      afterUnmount: WidgetsBinding.instance.endOfFrame,
    );
    _set(next);
    try {
      await closing;
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('閲覧位置の保存またはファイルの解放に失敗しました。')),
        );
      }
    }
  }

  void _pageChanged(String id, int page) {
    if (!mounted) return;
    _set(_w.updateView(id, (view) => view.copyWith(page: page)));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('ワークスペース'),
        actions: [
          IconButton(
            tooltip: '左右に分割',
            icon: const Icon(Icons.vertical_split),
            onPressed: () =>
                _addViews(_w.splitFocused(SplitAxis.horizontal, widget.ids)),
          ),
          IconButton(
            tooltip: '上下に分割',
            icon: const Icon(Icons.horizontal_split),
            onPressed: () =>
                _addViews(_w.splitFocused(SplitAxis.vertical, widget.ids)),
          ),
          IconButton(
            tooltip: 'フローティングで開く',
            icon: const Icon(Icons.picture_in_picture),
            onPressed: () {
              final key = _w.groupById(_w.focusedGroupId)?.active?.documentKey;
              _addViews(_w.addFloating(key, widget.ids));
            },
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, box) => Stack(
          children: [
            Positioned.fill(child: _pane(_w.root)),
            for (final f in _w.floats)
              if (!f.minimized) _floating(f, box.biggest),
          ],
        ),
      ),
    );
  }

  Widget _pane(PaneNode n) => switch (n) {
    TabGroup() => _tabGroup(n),
    Split() => _split(n),
  };

  Widget _split(Split s) {
    final horizontal = s.axis == SplitAxis.horizontal;
    return LayoutBuilder(
      builder: (context, box) {
        final total = horizontal ? box.maxWidth : box.maxHeight;
        if (total < 8) return const SizedBox.shrink();
        final minimum = math.min(48.0, total / 2);
        final a = (total * s.ratio).clamp(minimum, total - minimum);
        final divider = GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (d) {
            final delta = horizontal ? d.delta.dx : d.delta.dy;
            _set(_w.setSplitRatio(s.id, (a + delta) / total));
          },
          child: Container(
            width: horizontal ? 8 : null,
            height: horizontal ? null : 8,
            color: Theme.of(context).dividerColor,
          ),
        );
        final children = [
          SizedBox(
            width: horizontal ? a - 4 : null,
            height: horizontal ? null : a - 4,
            child: _pane(s.first),
          ),
          divider,
          Expanded(child: _pane(s.second)),
        ];
        return horizontal
            ? Row(children: children)
            : Column(children: children);
      },
    );
  }

  Widget _tabGroup(TabGroup g) {
    final focused = g.id == _w.focusedGroupId;
    final active = g.active;
    final scheme = Theme.of(context).colorScheme;
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(
          color: focused ? scheme.primary : Colors.transparent,
          width: 2,
        ),
      ),
      child: Column(
        children: [
          SizedBox(
            height: 40,
            child: ListView(
              scrollDirection: Axis.horizontal,
              children: [
                for (var i = 0; i < g.tabs.length; i++)
                  _TabChip(
                    label: widget.documents.title(g.tabs[i].documentKey),
                    selected: i == g.activeIndex,
                    onTap: () => _set(_w.activateTab(g.id, i)),
                    onClose: () => _close(g.tabs[i]),
                  ),
              ],
            ),
          ),
          Expanded(
            child: active == null
                ? const Center(child: Text('タブがありません'))
                : _DocumentView(
                    key: ValueKey(active.id),
                    view: active,
                    path: widget.documents.path(active),
                    onPageChanged: (page) => _pageChanged(active.id, page),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _floating(FloatingWindow f, Size area) {
    return Positioned(
      left: f.x,
      top: f.y,
      width: f.width,
      height: f.height,
      child: Material(
        elevation: 8,
        borderRadius: BorderRadius.circular(8),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            GestureDetector(
              onTapDown: (_) => _set(_w.bringToFront(f.group.id)),
              onPanUpdate: (d) => _set(
                _w.updateFloating(
                  f.group.id,
                  (fw) => fw.copyWith(
                    x: (fw.x + d.delta.dx).clamp(
                      0,
                      math.max(0, area.width - 80),
                    ),
                    y: (fw.y + d.delta.dy).clamp(
                      0,
                      math.max(0, area.height - 40),
                    ),
                  ),
                ),
              ),
              child: Container(
                height: 28,
                color: Theme.of(context).colorScheme.secondaryContainer,
                child: Row(
                  children: [
                    const SizedBox(width: 8),
                    const Icon(Icons.drag_indicator, size: 16),
                    const Spacer(),
                    IconButton(
                      iconSize: 16,
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.minimize),
                      onPressed: () => _set(
                        _w.updateFloating(
                          f.group.id,
                          (fw) => fw.copyWith(minimized: true),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Expanded(child: _tabGroup(f.group)),
          ],
        ),
      ),
    );
  }
}

class _TabChip extends StatelessWidget {
  const _TabChip({
    required this.label,
    required this.selected,
    required this.onTap,
    required this.onClose,
  });
  final String label;
  final bool selected;
  final VoidCallback onTap;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 4),
      child: InputChip(
        label: Text(label, overflow: TextOverflow.ellipsis),
        selected: selected,
        onPressed: onTap,
        onDeleted: onClose,
      ),
    );
  }
}

/// 1 ビュー分の PDF 表示。同じ documentKey の PdfDocumentRef は pdfrx 側で共有される
/// （PdfDocumentRefKey が同一のため）。ページ・倍率はビューごとに独立。
class _DocumentView extends StatelessWidget {
  const _DocumentView({
    super.key,
    required this.view,
    required this.path,
    required this.onPageChanged,
  });
  final ViewState view;
  final Future<String> path;

  /// 0 始まりのページ番号を通知する（ビューごとの状態として保存）。
  final ValueChanged<int> onPageChanged;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder(
      future: path,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return const Center(child: Text('PDFを読み込めませんでした。'));
        }
        final localPath = snapshot.data;
        if (localPath == null) {
          return const Center(child: CircularProgressIndicator());
        }
        return PdfViewer.file(
          localPath,
          initialPageNumber: view.page + 1,
          params: PdfViewerParams(
            onPageChanged: (pageNumber) {
              if (pageNumber != null && pageNumber - 1 != view.page) {
                onPageChanged(pageNumber - 1);
              }
            },
          ),
        );
      },
    );
  }
}
