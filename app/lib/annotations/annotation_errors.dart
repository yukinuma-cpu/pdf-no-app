import '../editor/pdf_action_messages.dart';
import '../l10n/app_localizations.dart';

String annotationErrorMessage(AppLocalizations l10n, Object error) {
  final code = pdfErrorCode(error);
  return pdfEditRestriction(l10n, error) ??
      pdfWriteBackMessage(l10n, code) ??
      switch (code) {
        _ => l10n.saveAnnotationsFailed,
      };
}
