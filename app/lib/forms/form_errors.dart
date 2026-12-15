import '../editor/pdf_action_messages.dart';
import '../l10n/app_localizations.dart';

String formErrorMessage(
  AppLocalizations l10n,
  Object error, {
  required String fallback,
}) {
  final message = error.toString();
  final code = pdfErrorCode(error);
  return pdfEditRestriction(l10n, error) ??
      pdfWriteBackMessage(l10n, code) ??
      switch (code) {
        'invalid_property'
            when message.contains('XFA forms cannot be edited') =>
          l10n.xfaFormsUnsupported,
        'invalid_property' when message.contains('exceeds MaxLen') =>
          l10n.pdfFormMaxLengthExceeded,
        _ => fallback,
      };
}
