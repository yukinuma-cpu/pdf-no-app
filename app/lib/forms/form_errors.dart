import 'package:flutter/services.dart';

String formErrorMessage(Object error, {required String fallback}) {
  final message = error.toString();
  final code = error is PlatformException
      ? error.code
      : RegExp(r'^(?:AnyhowException\()?([a-z_]+):')
            .firstMatch(message)
            ?.group(1);
  return switch (code) {
    'signed' => '電子署名付きの PDF は編集できません。',
    'encrypted' => '暗号化された PDF はフォーム入力できません。',
    'invalid_property' when message.contains('XFA forms cannot be edited') =>
      'XFA フォームには対応していません。',
    'invalid_property' when message.contains('exceeds MaxLen') =>
      'PDF の文字数上限を超えています。結合文字や一部の絵文字は短くしてください。',
    'conflict' || 'original_changed' => '元の PDF が他のアプリで変更されました。開き直してください。',
    _ => fallback,
  };
}
