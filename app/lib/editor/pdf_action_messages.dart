import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

const pdfDownloadMessage = 'クラウドからPDFをダウンロードしてから、もう一度お試しください。';
const pdfReselectMessage = 'PDFにアクセスできません。ファイルを選び直してください。';
const pdfExportDestinationMessage = '端末やクラウドの保存先を選びます。';

String? pdfReadMessage(String? code) => switch (code) {
  'download_required' || 'provider_timeout' => pdfDownloadMessage,
  'permission_lost' || 'not_found' => pdfReselectMessage,
  'not_seekable' => 'PDFを端末に保存してから、ファイルを選び直してください。',
  _ => null,
};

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
    'imposition_content_limit' =>
      '面付けできるページ内容の容量を超えました。ページ数やページ内容を減らした PDF でお試しください。',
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
