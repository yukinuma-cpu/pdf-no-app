import 'package:material_ui/material_ui.dart';

enum UnsavedEditAction { save, discard }

Future<UnsavedEditAction?> askUnsavedEditAction(
  BuildContext context, {
  String title = '変更を破棄しますか？',
}) => showDialog<UnsavedEditAction>(
  context: context,
  builder: (context) => AlertDialog(
    title: Text(title),
    content: const Text('変更は保存されていません。'),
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
      FilledButton(
        onPressed: () => Navigator.pop(context, UnsavedEditAction.save),
        child: const Text('保存'),
      ),
    ],
  ),
);
