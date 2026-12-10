import 'package:flutter/services.dart';

String annotationErrorMessage(Object error) {
  final code = error is PlatformException
      ? error.code
      : RegExp(r'^(?:AnyhowException\()?([a-z_]+):')
            .firstMatch(error.toString())
            ?.group(1);
  return switch (code) {
    'conflict' || 'original_changed' => '元の PDF が他のアプリで変更されました。開き直してください。',
    'signed' => '電子署名付きの PDF は編集できません。',
    'encrypted' => 'パスワードで保護された PDF は編集できません（閲覧のみ対応）',
    _ => '注釈を保存できませんでした。',
  };
}
