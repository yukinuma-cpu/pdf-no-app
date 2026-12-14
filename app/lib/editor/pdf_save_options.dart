import 'dart:convert';

import 'package:material_ui/material_ui.dart';

import '../l10n/app_localizations.dart';

typedef PdfProtection = ({String password, bool print, bool copy, bool modify});

enum PdfSaveDestination { app, library, external }

typedef PdfSaveOptions = ({
  String name,
  PdfProtection? protection,
  PdfSaveDestination destination,
});

String? _pdfPasswordError(
  AppLocalizations l10n,
  String password,
  String confirmation,
) {
  if (password.runes.length < 6) {
    return l10n.pdfPasswordTooShort;
  }
  if (utf8.encode(password).length > 127) {
    return l10n.pdfPasswordTooLong;
  }
  if (password != confirmation) {
    return l10n.pdfPasswordsMismatch;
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
        final l10n = AppLocalizations.of(context);
        void submit() {
          final message = protect
              ? _pdfPasswordError(l10n, password, confirmation)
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
            ? l10n.passwordStrengthHigh
            : length >= 10 && password.runes.toSet().length >= 5
            ? l10n.passwordStrengthMedium
            : l10n.passwordStrengthLow;
        return AlertDialog(
          title: Text(l10n.fileName),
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
                  items: [
                    DropdownMenuItem(
                      value: PdfSaveDestination.app,
                      child: Text(l10n.saveDestinationApp),
                    ),
                    DropdownMenuItem(
                      value: PdfSaveDestination.library,
                      child: Text(l10n.saveDestinationLibrary),
                    ),
                  ],
                )
              else
                Text(
                  external
                      ? l10n.pdfExportDestinationMessage
                      : l10n.saveInAppDetails,
                ),
              Text(canProtect ? l10n.pdfAesAvailable : l10n.pdfAesUnavailable),
              if (canProtect)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(l10n.passwordProtect),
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
                    labelText: l10n.password,
                    suffixIcon: IconButton(
                      tooltip: visible ? l10n.hidePassword : l10n.showPassword,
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
                  decoration: InputDecoration(labelText: l10n.confirmPassword),
                  onChanged: (value) => setState(() {
                    confirmation = value;
                    error = null;
                  }),
                  onFieldSubmitted: (_) => submit(),
                ),
                if (password.isNotEmpty) Text(l10n.passwordStrength(strength)),
                if (error != null) Text(error!),
                Text(l10n.passwordCannotBeRecovered),
                CheckboxListTile(
                  title: Text(l10n.allowPrinting),
                  value: print,
                  onChanged: (value) => setState(() => print = value ?? false),
                ),
                CheckboxListTile(
                  title: Text(l10n.allowCopying),
                  value: copy,
                  onChanged: (value) => setState(() => copy = value ?? false),
                ),
                CheckboxListTile(
                  title: Text(l10n.allowEditing),
                  value: modify,
                  onChanged: (value) => setState(() => modify = value ?? false),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(l10n.cancel),
            ),
            FilledButton(onPressed: submit, child: Text(l10n.save)),
          ],
        );
      },
    ),
  );
}
