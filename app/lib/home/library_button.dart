import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';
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
    this.onRelocated,
    this.onBrowsingChanged,
  });

  final FileAccessApi fileAccess;
  final Future<void> Function(PickedDocument) onOpen;
  final bool enabled;
  final LibraryStore? libraryStore;
  final LibraryRelocation? onRelocated;
  final ValueChanged<bool>? onBrowsingChanged;

  Future<void> _browse(BuildContext context) async {
    onBrowsingChanged?.call(true);
    Future<void>? opening;
    try {
      final document = await Navigator.of(context).push<PickedDocument>(
        MaterialPageRoute(
          builder: (_) => LibraryPage(
            fileAccess: fileAccess,
            store: libraryStore,
            onRelocated: onRelocated,
          ),
        ),
      );
      if (document != null && context.mounted) opening = onOpen(document);
    } finally {
      onBrowsingChanged?.call(false);
    }
    await opening;
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
    onPressed: enabled ? () => _browse(context) : null,
    icon: const Icon(Icons.folder_outlined),
    label: Text(AppLocalizations.of(context).library),
  );
}
