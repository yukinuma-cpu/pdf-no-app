import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const signedPdfMessage = '電子署名付きの PDF は編集できません。';
const protectedPdfMessage = 'パスワードで保護された PDF は編集できません（閲覧のみ対応）';

String? pdfWriteBackMessage(String? code) => switch (code) {
  'conflict' || 'original_changed' => '元の PDF が変更されました。別名で保存してください。',
  'read_only' || 'permission_lost' => '元の PDF に書き込めません。別名で保存してください。',
  _ => null,
};

String? pdfErrorCode(Object error) => error is PlatformException
    ? error.code
    : RegExp(r'^(?:AnyhowException\()?([a-z_]+):')
          .firstMatch(error.toString())
          ?.group(1);

String? pdfEditRestriction(Object error) {
  return switch (pdfErrorCode(error)) {
    'signed' || 'digitally_signed' => signedPdfMessage,
    'encrypted' => protectedPdfMessage,
    _ when error.toString().contains('encrypted PDFs cannot be edited') =>
      protectedPdfMessage,
    _ => null,
  };
}

Future<void> showPdfEditRestriction(
  BuildContext context,
  String message, {
  String? fileName,
}) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(
      fileName ??
          (message == protectedPdfMessage
              ? 'パスワードで保護された PDF です'
              : '電子署名付きの PDF です'),
    ),
    scrollable: true,
    content: Text(message),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('閉じる'),
      ),
    ],
  ),
);
