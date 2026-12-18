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
  Widget build(BuildContext context) => HomeActionBox(
    icon: Icons.folder_outlined,
    label: AppLocalizations.of(context).library,
    onPressed: enabled ? () => _browse(context) : null,
  );
}

class HomeActionBox extends StatelessWidget {
  const HomeActionBox({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => OutlinedButton(
    style: OutlinedButton.styleFrom(
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(12)),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
    ),
    onPressed: onPressed,
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(icon),
        Text(label, textAlign: TextAlign.center),
      ],
    ),
  );
}
