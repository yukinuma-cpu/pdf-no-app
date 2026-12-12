import 'package:material_ui/material_ui.dart';

enum UnsavedEditAction { save, discard }

Future<UnsavedEditAction?> askUnsavedEditAction(
  BuildContext context, {
  String title = '変更を破棄しますか？',
  String message = '変更は保存されていません。',
  bool canSave = true,
}) => showDialog<UnsavedEditAction>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
    content: Text(message),
    scrollable: true,
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('キャンセル'),
      ),
      TextButton(
        onPressed: () => Navigator.pop(context, UnsavedEditAction.discard),
        child: const Text('破棄'),
      ),
      if (canSave)
        FilledButton(
          onPressed: () => Navigator.pop(context, UnsavedEditAction.save),
          child: const Text('保存'),
        ),
    ],
  ),
);

Future<bool> confirmDiscardPdfResult(BuildContext context) async =>
    await askUnsavedEditAction(
      context,
      title: '結果を破棄しますか？',
      message: '結果は保存されていません。画面を閉じると結果が消えます。',
      canSave: false,
    ) ==
    UnsavedEditAction.discard;
