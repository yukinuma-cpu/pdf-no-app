import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import 'pdf_action_messages.dart';

typedef PdfProtection = ({String password, bool print, bool copy, bool modify});

enum PdfSaveDestination { app, library, external }

typedef PdfSaveOptions = ({
  String name,
  PdfProtection? protection,
  PdfSaveDestination destination,
});

String? pdfPasswordError(String password, String confirmation) {
  if (password.runes.length < 6) {
    return 'パスワードは6文字以上で入力してください。';
  }
  if (utf8.encode(password).length > 127) {
    return 'パスワードはUTF-8で127バイト以下にしてください。';
  }
  if (password != confirmation) {
    return 'パスワードが一致しません。';
  }
  return null;
}

Future<PdfSaveOptions?> askPdfSaveOptions(
  BuildContext context,
  String suggested, {
  bool canProtect = true,
  bool external = false,
  bool offerLibrary = false,
}) {
  assert(!external || !offerLibrary);
  var name = suggested;
  var destination = external
      ? PdfSaveDestination.external
      : PdfSaveDestination.app;
  var protect = false;
  var visible = false;
  var password = '';
  var confirmation = '';
  var print = true;
  var copy = true;
  var modify = true;
  String? error;
  return showDialog<PdfSaveOptions>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) {
        void submit() {
          final message = protect
              ? pdfPasswordError(password, confirmation)
              : null;
          if (message != null) {
            setState(() => error = message);
            return;
          }
          Navigator.pop(context, (
            name: name,
            destination: destination,
            protection: protect
                ? (password: password, print: print, copy: copy, modify: modify)
                : null,
          ));
        }

        final length = password.runes.length;
        final strength = length >= 16 && password.runes.toSet().length >= 8
            ? '高'
            : length >= 10 && password.runes.toSet().length >= 5
            ? '中'
            : '低';
        return AlertDialog(
          title: const Text('ファイル名'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                initialValue: suggested,
                autofocus: true,
                onChanged: (value) => name = value,
                onFieldSubmitted: (_) {
                  if (!protect) {
                    submit();
                  }
                },
              ),
              if (offerLibrary)
                DropdownButton<PdfSaveDestination>(
                  value: destination,
                  isExpanded: true,
                  onChanged: (value) {
                    if (value != null) setState(() => destination = value);
                  },
                  items: const [
                    DropdownMenuItem(
                      value: PdfSaveDestination.app,
                      child: Text('保存先 アプリ内'),
                    ),
                    DropdownMenuItem(
                      value: PdfSaveDestination.library,
                      child: Text('保存先 ライブラリ'),
                    ),
                  ],
                )
              else
                Text(external ? pdfExportDestinationMessage : 'アプリ内に保存します。'),
              Text(
                canProtect
                    ? 'AES-256 でパスワード保護できます。'
                    : 'この操作では AES-256 でパスワード保護できません。',
              ),
              if (canProtect)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('パスワードで保護'),
                  value: protect,
                  onChanged: (value) => setState(() {
                    protect = value ?? false;
                    if (!protect) {
                      password = '';
                      confirmation = '';
                      visible = false;
                      error = null;
                    }
                  }),
                ),
              if (protect) ...[
                TextFormField(
                  key: const ValueKey('protect-password'),
                  obscureText: !visible,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: 'パスワード',
                    suffixIcon: IconButton(
                      tooltip: visible ? 'パスワードを隠す' : 'パスワードを表示',
                      onPressed: () => setState(() => visible = !visible),
                      icon: Icon(
                        visible ? Icons.visibility_off : Icons.visibility,
                      ),
                    ),
                  ),
                  onChanged: (value) => setState(() {
                    password = value;
                    error = null;
                  }),
                ),
                TextFormField(
                  key: const ValueKey('protect-confirmation'),
                  obscureText: !visible,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: const InputDecoration(labelText: 'パスワード（確認）'),
                  onChanged: (value) => setState(() {
                    confirmation = value;
                    error = null;
                  }),
                  onFieldSubmitted: (_) => submit(),
                ),
                if (password.isNotEmpty) Text('強度の目安 $strength'),
                if (error != null) Text(error!),
                const Text('パスワードを忘れると開けません（復元手段はありません）'),
                CheckboxListTile(
                  title: const Text('印刷を許可'),
                  value: print,
                  onChanged: (value) => setState(() => print = value ?? false),
                ),
                CheckboxListTile(
                  title: const Text('コピーを許可'),
                  value: copy,
                  onChanged: (value) => setState(() => copy = value ?? false),
                ),
                CheckboxListTile(
                  title: const Text('編集を許可'),
                  value: modify,
                  onChanged: (value) => setState(() => modify = value ?? false),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('キャンセル'),
            ),
            FilledButton(onPressed: submit, child: const Text('保存')),
          ],
        );
      },
    ),
  );
}
