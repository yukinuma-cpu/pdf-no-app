import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

String? pdfReadMessage(AppLocalizations l10n, String? code) => switch (code) {
  'download_required' || 'provider_timeout' => l10n.pdfDownloadMessage,
  'permission_lost' || 'not_found' => l10n.pdfReselectMessage,
  'not_seekable' => l10n.pdfNotSeekable,
  _ => null,
};

String? pdfWriteBackMessage(AppLocalizations l10n, String? code) =>
    switch (code) {
      'conflict' || 'original_changed' => l10n.pdfWriteConflict,
      'read_only' || 'permission_lost' => l10n.pdfWritePermissionLost,
      _ => null,
    };

String? pdfErrorCode(Object error) => error is PlatformException
    ? error.code
    : RegExp(r'^(?:AnyhowException\()?([a-z_]+):')
          .firstMatch(error.toString())
          ?.group(1);

String? pdfEditRestriction(AppLocalizations l10n, Object error) {
  return switch (pdfErrorCode(error)) {
    'signed' || 'digitally_signed' => l10n.signedPdfMessage,
    'encrypted' => l10n.protectedPdfMessage,
    'imposition_content_limit' => l10n.impositionContentLimit,
    _ when error.toString().contains('encrypted PDFs cannot be edited') =>
      l10n.protectedPdfMessage,
    _ => null,
  };
}

Future<void> showPdfEditRestriction(
  BuildContext context,
  String message, {
  String? fileName,
}) => showDialog<void>(
  context: context,
  builder: (context) {
    final l10n = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(
        fileName ??
            (message == l10n.protectedPdfMessage
                ? l10n.protectedPdfTitle
                : l10n.signedPdfTitle),
      ),
      scrollable: true,
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(l10n.close),
        ),
      ],
    );
  },
);
