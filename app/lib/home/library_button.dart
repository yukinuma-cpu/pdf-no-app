import 'package:material_ui/material_ui.dart';

import '../library/library_page.dart';
import '../library/library_store.dart';
import '../platform/file_access.dart';

class HomeLibraryButton extends StatelessWidget {
  const HomeLibraryButton({
    super.key,
    required this.fileAccess,
    required this.onOpen,
    this.enabled = true,
    this.libraryStore,
  });

  final FileAccessApi fileAccess;
  final Future<void> Function(PickedDocument) onOpen;
  final bool enabled;
  final LibraryStore? libraryStore;

  Future<void> _browse(BuildContext context) async {
    final document = await Navigator.of(context).push<PickedDocument>(
      MaterialPageRoute(
        builder: (_) =>
            LibraryPage(fileAccess: fileAccess, store: libraryStore),
      ),
    );
    if (document != null && context.mounted) await onOpen(document);
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: enabled ? () => _browse(context) : null,
    icon: const Icon(Icons.folder_outlined),
    label: const Text('ライブラリ', maxLines: 1, overflow: TextOverflow.ellipsis),
  );
}
