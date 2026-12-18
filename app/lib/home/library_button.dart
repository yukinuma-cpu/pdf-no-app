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

/// One of the boxes in the row at the top of the home screen.
///
/// Every box has the same height whatever its label: the label takes at most
/// two lines (ellipsized beyond), so a long label such as a tab count does not
/// make its box taller than the others. The width comes from the parent.
class HomeActionBox extends StatelessWidget {
  const HomeActionBox({
    super.key,
    required this.icon,
    required this.label,
    this.onPressed,
    this.filled = false,
    this.buttonKey,
  });
  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  /// The primary action is drawn filled.
  final bool filled;

  /// Key for the button itself (tests and screenshots find it by key).
  final Key? buttonKey;

  /// The height every box shares at the current text size.
  static double heightOf(BuildContext context) =>
      24 + 4 + MediaQuery.textScalerOf(context).scale(14) * 1.45 * 2 + 20;

  @override
  Widget build(BuildContext context) {
    const shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(12)),
    );
    const padding = EdgeInsets.symmetric(horizontal: 4, vertical: 8);
    final child = Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon),
        const SizedBox(height: 4),
        Flexible(
          child: Text(
            label,
            textAlign: TextAlign.center,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ],
    );
    return SizedBox(
      height: heightOf(context),
      child: filled
          ? FilledButton(
              key: buttonKey,
              style: FilledButton.styleFrom(shape: shape, padding: padding),
              onPressed: onPressed,
              child: child,
            )
          : OutlinedButton(
              key: buttonKey,
              style: OutlinedButton.styleFrom(shape: shape, padding: padding),
              onPressed: onPressed,
              child: child,
            ),
    );
  }
}
