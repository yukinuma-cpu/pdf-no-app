import '../l10n/app_localizations.dart';

import 'package:material_ui/material_ui.dart';

enum UnsavedEditAction { save, discard }

Future<UnsavedEditAction?> askUnsavedEditAction(
  BuildContext context, {
  String? title,
  String? message,
  bool canSave = true,
}) => showDialog<UnsavedEditAction>(
  context: context,
  builder: (context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(title ?? l10n.discardChangesConfirm),
      content: Text(message ?? l10n.unsavedChanges),
      scrollable: true,
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.cancel),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, UnsavedEditAction.discard),
          child: Text(l10n.discard),
        ),
        if (canSave)
          FilledButton(
            onPressed: () => Navigator.pop(context, UnsavedEditAction.save),
            child: Text(l10n.save),
          ),
      ],
    );
  },
);

Future<bool> confirmDiscardPdfResult(BuildContext context) async =>
    await askUnsavedEditAction(
      context,
      title: AppLocalizations.of(context).discardResultConfirm,
      message: AppLocalizations.of(context).discardResultDetails,
      canSave: false,
    ) ==
    UnsavedEditAction.discard;
