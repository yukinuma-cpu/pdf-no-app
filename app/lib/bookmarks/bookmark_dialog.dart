import 'package:material_ui/material_ui.dart';

import 'bookmark_repository.dart';

/// Prompts for a bookmark name and saves it for the given one-based [page].
/// Returns its ID, or null when the dialog is cancelled.
Future<int?> showAddBookmarkDialog({
  required BuildContext context,
  required BookmarkRepository repository,
  required String docKey,
  required int page,
  DateTime Function()? clock,
  VoidCallback? onSaveError,
}) async {
  validateBookmarkPage(page);
  return showDialog<int>(
    context: context,
    builder: (_) => _BookmarkNameDialog<int>(
      title: 'しおりを追加',
      initialName: 'p.$page',
      onSaveError: onSaveError,
      save: (name) => repository.add(
        docKey: docKey,
        page: page,
        name: name,
        createdMs: (clock ?? DateTime.now)().millisecondsSinceEpoch,
      ),
    ),
  );
}

Future<bool?> showRenameBookmarkDialog({
  required BuildContext context,
  required BookmarkRepository repository,
  required Bookmark bookmark,
}) => showDialog<bool>(
  context: context,
  builder: (_) => _BookmarkNameDialog<bool>(
    title: 'しおりの名前を変更',
    initialName: bookmark.name,
    save: (name) async {
      await repository.rename(id: bookmark.id, name: name);
      return true;
    },
  ),
);

class _BookmarkNameDialog<T> extends StatefulWidget {
  const _BookmarkNameDialog({
    required this.title,
    required this.initialName,
    required this.save,
    this.onSaveError,
  });

  final String title;
  final String initialName;
  final Future<T> Function(String) save;
  final VoidCallback? onSaveError;

  @override
  State<_BookmarkNameDialog<T>> createState() => _BookmarkNameDialogState<T>();
}

class _BookmarkNameDialogState<T> extends State<_BookmarkNameDialog<T>> {
  final _form = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.initialName);
  bool _saving = false;
  bool _saveError = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_saving) {
      return;
    }
    if (_saveError) {
      setState(() {
        _saveError = false;
      });
    }
    if (!_form.currentState!.validate()) {
      return;
    }
    setState(() {
      _saving = true;
    });
    try {
      final result = await widget.save(_name.text.trim());
      if (mounted) {
        Navigator.of(context).pop(result);
      }
    } catch (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _saving = false;
        _saveError = true;
      });
      widget.onSaveError?.call();
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_saving,
    child: AlertDialog(
      title: Text(widget.title),
      content: Form(
        key: _form,
        child: TextFormField(
          controller: _name,
          autofocus: true,
          enabled: !_saving,
          decoration: InputDecoration(
            labelText: '名前',
            errorText: _saveError ? 'しおりを保存できませんでした。' : null,
          ),
          validator: bookmarkNameError,
          onChanged: (_) {
            if (_saveError) {
              setState(() {
                _saveError = false;
              });
            }
          },
          onFieldSubmitted: (_) => _submit(),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('キャンセル'),
        ),
        FilledButton(
          onPressed: _saving ? null : _submit,
          child: const Text('保存'),
        ),
      ],
    ),
  );
}
