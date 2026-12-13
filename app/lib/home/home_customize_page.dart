import 'package:material_ui/material_ui.dart';

import 'home_layout.dart';
import 'settings_store.dart';

const homeItemLabels = {
  HomeItemType.openFiles: 'PDFを開く',
  HomeItemType.folders: 'ライブラリ',
  HomeItemType.recentFiles: '最近のファイル',
  HomeItemType.favorites: 'お気に入り',
  HomeItemType.historyTimeline: '履歴のタイムライン',
  HomeItemType.historyCalendar: '履歴のカレンダー',
};

class HomeCustomizePage extends StatefulWidget {
  const HomeCustomizePage({
    super.key,
    required this.initial,
    required this.settings,
    this.autoRestoreWorkspace = false,
  });

  final HomeLayout initial;
  final SettingsStore settings;
  final bool autoRestoreWorkspace;

  @override
  State<HomeCustomizePage> createState() => _HomeCustomizePageState();
}

class _HomeCustomizePageState extends State<HomeCustomizePage> {
  late HomeLayout _layout = widget.initial;
  late bool _autoRestoreWorkspace = widget.autoRestoreWorkspace;
  bool _saving = false;

  Future<void> _save(Future<void> Function() save, VoidCallback apply) async {
    if (_saving) return;
    setState(() => _saving = true);
    try {
      await save();
      if (mounted) setState(apply);
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('ホームの設定を保存できませんでした。')));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _update(HomeLayout next) =>
      _save(() => widget.settings.saveHomeLayout(next), () => _layout = next);

  @override
  Widget build(BuildContext context) {
    final items = _layout.items.where(homeItemLabels.containsKey).toList();
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(20) >= 30
              ? 112
              : null,
          titleTextStyle: Theme.of(context).textTheme.titleMedium,
          title: const Text('ホームをカスタマイズ'),
        ),
        body: SafeArea(
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: ReorderableListView(
                buildDefaultDragHandles: false,
                header: SwitchListTile(
                  title: const Text('起動時に前回のワークスペースを開く'),
                  value: _autoRestoreWorkspace,
                  onChanged: _saving
                      ? null
                      : (enabled) => _save(
                          () =>
                              widget.settings.saveAutoRestoreWorkspace(enabled),
                          () => _autoRestoreWorkspace = enabled,
                        ),
                ),
                onReorderItem: (oldIndex, newIndex) {
                  if (oldIndex == newIndex) return;
                  final old = _layout.items.indexOf(items[oldIndex]);
                  final target =
                      _layout.items.indexOf(items[newIndex]) +
                      (newIndex > oldIndex ? 1 : 0);
                  _update(_layout.move(old, target));
                },
                footer: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('追加できる項目'),
                    ),
                    for (final item in _layout.available.where(
                      homeItemLabels.containsKey,
                    ))
                      ListTile(
                        enabled: !_saving,
                        title: Text(homeItemLabels[item]!),
                        leading: const Icon(Icons.add),
                        onTap: () => _update(_layout.add(item)),
                      ),
                  ],
                ),
                children: [
                  for (final (index, item) in items.indexed)
                    ListTile(
                      key: ValueKey(item),
                      title: Text(homeItemLabels[item]!),
                      leading: ReorderableDragStartListener(
                        key: ValueKey('drag-${item.name}'),
                        index: index,
                        enabled: !_saving,
                        child: const Padding(
                          padding: EdgeInsets.all(12),
                          child: Icon(Icons.drag_handle),
                        ),
                      ),
                      trailing: item == HomeItemType.openFiles
                          ? null
                          : IconButton(
                              tooltip: '${homeItemLabels[item]}を削除',
                              onPressed: _saving
                                  ? null
                                  : () => _update(_layout.remove(item)),
                              icon: const Icon(Icons.remove_circle_outline),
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
