import '../l10n/app_localizations.dart';

import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:material_ui/material_ui.dart';

import 'reader_toolbar_layout.dart';
import 'settings_store.dart';

Map<ReaderToolbarItem, String> readerToolbarItemLabels(AppLocalizations l10n) =>
    {
      ReaderToolbarItem.page: l10n.toolbarGoToPage,
      ReaderToolbarItem.search: l10n.textSearch,
      ReaderToolbarItem.outline: l10n.outline,
      ReaderToolbarItem.thumbnails: l10n.thumbnails,
      ReaderToolbarItem.bookmarkAdd: l10n.addBookmark,
      ReaderToolbarItem.bookmarks: l10n.bookmarks,
      ReaderToolbarItem.annotations: l10n.annotations,
      ReaderToolbarItem.forms: l10n.formFilling,
      ReaderToolbarItem.organize: l10n.organizePages,
      ReaderToolbarItem.print: l10n.print,
      ReaderToolbarItem.share: l10n.share,
      ReaderToolbarItem.pageLayout: l10n.displayMode,
      ReaderToolbarItem.bindingDirection: l10n.bindingDirection,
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
  AppLocalizations get l10n => AppLocalizations.of(context);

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
        ).showSnackBar(SnackBar(content: Text(l10n.toolbarSettingsSaveFailed)));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final labels = readerToolbarItemLabels(l10n);
    return PopScope(
      canPop: !_saving,
      child: Scaffold(
        appBar: AppBar(
          toolbarHeight: MediaQuery.textScalerOf(context).scale(20) >= 30
              ? 128
              : null,
          titleTextStyle: Theme.of(context).textTheme.titleMedium,
          title: Text(
            l10n.customizeToolbar,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          actions: [
            IconButton(
              tooltip: l10n.resetToDefaults,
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
                header: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(l10n.toolbarOverflowHint),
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
                      title: Text(labels[item]!),
                      leading: ReorderableDragStartListener(
                        key: ValueKey('toolbar-drag-${item.name}'),
                        index: index,
                        enabled: !_saving,
                        child: Semantics(
                          container: true,
                          label: l10n.reorderToolbarItem(labels[item]!),
                          button: true,
                          // Dragging is not available to screen readers and
                          // keyboards, so offer one-step moves as actions.
                          customSemanticsActions: _saving
                              ? const {}
                              : {
                                  if (index > 0)
                                    CustomSemanticsAction(
                                      label: l10n.moveUp,
                                    ): () =>
                                        _update(_layout.move(index, index - 1)),
                                  if (index < _layout.items.length - 1)
                                    CustomSemanticsAction(
                                      label: l10n.moveDown,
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
                        label: l10n.showToolbarItem(labels[item]!),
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
