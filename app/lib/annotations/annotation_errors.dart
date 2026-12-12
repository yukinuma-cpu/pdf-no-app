import '../editor/pdf_action_messages.dart';

String annotationErrorMessage(Object error) {
  final code = pdfErrorCode(error);
  return pdfEditRestriction(error) ??
      pdfWriteBackMessage(code) ??
      switch (code) {
        _ => '注釈を保存できませんでした。',
      };
}
