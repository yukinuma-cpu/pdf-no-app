import 'package:material_ui/material_ui.dart';

import '../platform/file_access.dart';
import 'edit_autosave.dart';

class EditRecoveryPanel extends StatefulWidget {
  const EditRecoveryPanel({
    super.key,
    required this.recovery,
    required this.initialDrafts,
    required this.access,
    required this.onRestore,
  });

  final EditRecovery recovery;
  final Future<List<EditDraft>> initialDrafts;
  final FileAccessApi access;
  final Future<void> Function(EditDraft draft) onRestore;

  @override
  State<EditRecoveryPanel> createState() => _EditRecoveryPanelState();
}

class _EditRecoveryPanelState extends State<EditRecoveryPanel>
    with AutomaticKeepAliveClientMixin<EditRecoveryPanel> {
  late Future<List<EditDraft>> _drafts = widget.initialDrafts;
  bool _busy = false;

  @override
  bool get wantKeepAlive => true;

  Future<void> _act(EditDraft draft, {required bool restore}) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      final status = restore
          ? await widget.recovery.originalStatus(draft, widget.access)
          : null;
      if (!mounted) return;
      final accepted = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          scrollable: true,
          title: Text(restore ? '前回の編集を復元' : '作業コピーを破棄しますか？'),
          content: Text(switch (status) {
            OriginalStatus.changed =>
              '${draft.title}\n元のPDFは編集開始後に変更されています。復元した編集は別名で保存できます。',
            OriginalStatus.unavailable =>
              '${draft.title}\n元のPDFを確認できませんでした。復元した編集は別名で保存できます。',
            OriginalStatus.unchanged => '${draft.title}\n復元した編集は別名で保存できます。',
            null => '${draft.title}\nアプリ内の作業コピーを削除します。',
          }),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('キャンセル'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(restore ? '復元' : '破棄する'),
            ),
          ],
        ),
      );
      if (accepted != true || !mounted) return;
      if (restore) {
        await widget.onRestore(draft);
      } else {
        await widget.recovery.discard(draft);
      }
      if (mounted) setState(() => _drafts = widget.recovery.drafts());
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(restore ? '編集を復元できませんでした。' : '作業コピーを破棄できませんでした。'),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    return FutureBuilder<List<EditDraft>>(
      future: _drafts,
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return TextButton(
            onPressed: _busy
                ? null
                : () => setState(() => _drafts = widget.recovery.drafts()),
            child: const Text('作業コピーを確認できませんでした。再試行'),
          );
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final draft in snapshot.data ?? const <EditDraft>[])
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        draft.title,
                        style: Theme.of(context).textTheme.titleMedium,
                      ),
                      Wrap(
                        spacing: 8,
                        children: [
                          FilledButton(
                            onPressed: _busy
                                ? null
                                : () => _act(draft, restore: true),
                            child: const Text('前回の編集を復元'),
                          ),
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => _act(draft, restore: false),
                            child: const Text('破棄'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}
