import 'package:material_ui/material_ui.dart';
import 'package:pdfrx/pdfrx.dart';

import '../l10n/app_localizations.dart';

typedef OpenViewerPdf = Future<PdfDocument> Function(
  String path,
  PdfPasswordProvider provider,
);

Future<PdfDocument> openViewerPdf(
  String path,
  PdfPasswordProvider provider,
) async {
  await pdfrxFlutterInitialize();
  return PdfDocument.openFile(
    path,
    passwordProvider: provider,
    useProgressiveLoading: true,
  );
}

class ViewerPasswordCancelled implements Exception {
  const ViewerPasswordCancelled();
}

/// Shared by the views of an open document. Only a successful attempt is kept.
class ViewerPassword {
  // Test Lab runs the integration test in a release build.
  @visibleForTesting
  static bool logIntegrationDiagnostics = false;

  static int _nextDiagnosticOpenId = 0;

  String? _password;
  bool _closed = false;

  void close() {
    _closed = true;
    _password = null;
  }

  Future<PdfDocument> open(
    String path, {
    required OpenViewerPdf openPdf,
    required Future<String?> Function(bool incorrect) prompt,
  }) async {
    var candidate = _password;
    var attempted = false;
    final diagnosticId = logIntegrationDiagnostics
        ? ++_nextDiagnosticOpenId
        : null;
    var providerCalls = 0;
    if (diagnosticId != null) {
      debugPrint('PDF password open #$diagnosticId: start');
    }
    final PdfDocument document;
    try {
      // pdfrx tries an empty password first and calls back on FPDF_ERR_PASSWORD.
      document = await openPdf(path, () async {
        if (diagnosticId != null) {
          providerCalls++;
          debugPrint(
            'PDF password open #$diagnosticId: provider #$providerCalls '
            'incorrect=$attempted previousResult=FPDF_ERR_PASSWORD (4)',
          );
        }
        if (_closed) {
          throw const ViewerPasswordCancelled();
        }
        final fromCache = !attempted && candidate != null;
        if (!fromCache) {
          candidate = await prompt(attempted);
        }
        final submitted = candidate;
        if (_closed || submitted == null) {
          throw const ViewerPasswordCancelled();
        }
        if (diagnosticId != null) {
          debugPrint(
            'PDF password open #$diagnosticId: provider #$providerCalls '
            'candidateLength=${submitted.length} fromCache=$fromCache',
          );
        }
        attempted = true;
        return submitted;
      });
    } catch (error) {
      if (diagnosticId != null) {
        final code = error is PdfException ? error.errorCode : null;
        debugPrint(
          'PDF password open #$diagnosticId: providerCalls=$providerCalls '
          'errorType=${error.runtimeType} pdfiumErrorCode=$code',
        );
      }
      rethrow;
    }
    if (diagnosticId != null) {
      debugPrint(
        'PDF password open #$diagnosticId: success providerCalls=$providerCalls',
      );
    }
    if (!_closed) {
      _password = attempted ? candidate : null;
    }
    return document;
  }
}

Future<String?> showPdfPasswordDialog(
  BuildContext context, {
  required bool incorrect,
}) => showDialog<String>(
  context: context,
  barrierDismissible: false,
  builder: (_) => _PdfPasswordDialog(incorrect: incorrect),
);

class _PdfPasswordDialog extends StatefulWidget {
  const _PdfPasswordDialog({required this.incorrect});

  final bool incorrect;

  @override
  State<_PdfPasswordDialog> createState() => _PdfPasswordDialogState();
}

class _PdfPasswordDialogState extends State<_PdfPasswordDialog> {
  AppLocalizations get l10n => AppLocalizations.of(context);

  final _input = TextEditingController();
  bool _obscure = true;

  void _submit() => Navigator.of(context).pop(_input.text);

  @override
  void dispose() {
    _input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    scrollable: true,
    title: Text(l10n.enterPdfPassword),
    content: TextField(
      controller: _input,
      autofocus: true,
      obscureText: _obscure,
      autocorrect: false,
      enableSuggestions: false,
      enableIMEPersonalizedLearning: false,
      textInputAction: TextInputAction.done,
      onSubmitted: (_) => _submit(),
      decoration: InputDecoration(
        labelText: l10n.password,
        errorText: widget.incorrect ? l10n.incorrectPassword : null,
        suffixIcon: IconButton(
          tooltip: _obscure ? l10n.showPassword : l10n.hidePassword,
          icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off),
          onPressed: () {
            setState(() {
              _obscure = !_obscure;
            });
          },
        ),
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.of(context).pop(),
        child: Text(l10n.cancel),
      ),
      FilledButton(onPressed: _submit, child: Text(l10n.open)),
    ],
  );
}
