import '../l10n/app_localizations.dart';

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
  AppLocalizations get l10n => AppLocalizations.of(context);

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
          title: Text(
            restore
                ? l10n.restorePreviousEdits
                : l10n.discardWorkingCopyConfirm,
          ),
          content: Text(switch (status) {
            OriginalStatus.changed => l10n.restoreChangedOriginal(draft.title),
            OriginalStatus.unavailable => l10n.restoreUnknownOriginal(
              draft.title,
            ),
            OriginalStatus.unchanged => l10n.restoreOriginalUnchanged(
              draft.title,
            ),
            null => l10n.discardWorkingCopyDetails(draft.title),
          }),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(l10n.cancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(restore ? l10n.restore : l10n.discardAction),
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
            content: Text(
              restore ? l10n.restoreEditsFailed : l10n.discardWorkingCopyFailed,
            ),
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
            child: Text(l10n.retryWorkingCopies),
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
                            child: Text(l10n.restorePreviousEdits),
                          ),
                          TextButton(
                            onPressed: _busy
                                ? null
                                : () => _act(draft, restore: false),
                            child: Text(l10n.discard),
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
