import '../editor/pdf_action_messages.dart';

String formErrorMessage(Object error, {required String fallback}) {
  final message = error.toString();
  final code = pdfErrorCode(error);
  return pdfEditRestriction(error) ??
      pdfWriteBackMessage(code) ??
      switch (code) {
        'invalid_property'
            when message.contains('XFA forms cannot be edited') =>
          'XFA フォームには対応していません。',
        'invalid_property' when message.contains('exceeds MaxLen') =>
          'PDF の文字数上限を超えています。結合文字や一部の絵文字は短くしてください。',
        _ => fallback,
      };
}
