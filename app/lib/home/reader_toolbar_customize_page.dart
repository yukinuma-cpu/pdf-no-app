import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import 'reader_toolbar_layout.dart';
import 'settings_store.dart';

const readerToolbarItemLabels = {
  ReaderToolbarItem.page: 'ページ移動',
  ReaderToolbarItem.search: 'テキスト検索',
  ReaderToolbarItem.outline: '目次',
  ReaderToolbarItem.thumbnails: 'サムネイル',
  ReaderToolbarItem.bookmarkAdd: 'しおりを追加',
  ReaderToolbarItem.bookmarks: 'しおり一覧',
  ReaderToolbarItem.annotations: '注釈',
  ReaderToolbarItem.forms: 'フォーム入力',
  ReaderToolbarItem.organize: 'ページを整理',
  ReaderToolbarItem.print: '印刷',
  ReaderToolbarItem.share: '共有',
  ReaderToolbarItem.pageLayout: '表示モード',
  ReaderToolbarItem.bindingDirection: '綴じ方向',
};

class ReaderToolbarCustomizePage extends StatefulWidget {
  const ReaderToolbarCustomizePage({
    super.key,
    required this.initial,
    required this.settings,
    required this.onChanged,
  });

  final ReaderToolbarLayout initial;
  final SettingsStore settings;
  final ValueChanged<ReaderToolbarLayout> onChanged;

  @override
  State<ReaderToolbarCustomizePage> createState() =>
      _ReaderToolbarCustomizePageState();
}

class _ReaderToolbarCustomizePageState
    extends State<ReaderToolbarCustomizePage> {
  late ReaderToolbarLayout _layout = widget.initial;
  bool _saving = false;

  Future<void> _update(ReaderToolbarLayout next) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await widget.settings.saveReaderToolbarLayout(next);
      if (mounted) {
        setState(() => _layout = next);
        widget.onChanged(next);
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(
          context,
        ).showSnackBar(const SnackBar(content: Text('ツールバーの設定を保存できませんでした。')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(20) >= 30
              ? 128
              : null,
          titleTextStyle: Theme.of(context).textTheme.titleMedium,
          title: const Text('ツールバーをカスタマイズ'),
          actions: [
            IconButton(
              tooltip: '初期状態に戻す',
              onPressed: _saving
                  ? null
                  : () => _update(ReaderToolbarLayout.defaults),
              icon: const Icon(Icons.restart_alt),
            ),
          ],
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ReorderableListView(
                buildDefaultDragHandles: false,
                header: const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text('表示できない操作や非表示の操作は「その他」から使えます。'),
                ),
                onReorderItem: (oldIndex, newIndex) {
                  if (oldIndex != newIndex) {
                    _update(_layout.move(oldIndex, newIndex));
                  }
                },
                children: [
                  for (final (index, item) in _layout.items.indexed)
                    ListTile(
                      key: ValueKey(item),
                      title: Text(readerToolbarItemLabels[item]!),
                      leading: ReorderableDragStartListener(
                        key: ValueKey('toolbar-drag-${item.name}'),
                        index: index,
                        enabled: !_saving,
                        child: Semantics(
                          container: true,
                          label: '${readerToolbarItemLabels[item]}を並べ替え',
                          button: true,
                          // Dragging is not available to screen readers and
                          // keyboards, so offer one-step moves as actions.
                          customSemanticsActions: _saving
                              ? const {}
                              : {
                                  if (index > 0)
                                    const CustomSemanticsAction(
                                      label: '上へ移動',
                                    ): () =>
                                        _update(_layout.move(index, index - 1)),
                                  if (index < _layout.items.length - 1)
                                    const CustomSemanticsAction(
                                      label: '下へ移動',
                                    ): () =>
                                        _update(_layout.move(index, index + 2)),
                                },
                          child: const Padding(
                            padding: EdgeInsets.all(12),
                            child: Icon(Icons.drag_handle),
                          ),
                        ),
                      ),
                      trailing: Semantics(
                        label: '${readerToolbarItemLabels[item]}をツールバーに表示',
                        child: Switch(
                          value: _layout.visibleItems.contains(item),
                          onChanged: _saving
                              ? null
                              : (visible) =>
                                    _update(_layout.setVisible(item, visible)),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
