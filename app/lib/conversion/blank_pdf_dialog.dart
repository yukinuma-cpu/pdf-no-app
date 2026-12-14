import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../editor/page_edit_files.dart';
import '../l10n/app_localizations.dart';
import '../library/library_store.dart';
import '../platform/file_access.dart';
import '../src/rust/api/editor_api.dart';

const _maxPages = 1000;
const _maxMillimeters = 5080;
const _pointsPerMillimeter = 72 / 25.4;
const _paperSizes = <String, Size>{
  'A4': Size(210, 297),
  'A5': Size(148, 210),
  'B5': Size(182, 257),
  'letter': Size(215.9, 279.4),
};

typedef BlankPdfBuilder = Future<PickedDocument> Function(
  Size sizeInPoints,
  int pageCount,
);

Future<PickedDocument?> chooseAndCreateBlankPdf(
  BuildContext context, {
  BlankPdfBuilder? create,
}) async {
  final l10n = AppLocalizations.of(context);
  final form = GlobalKey<FormState>();
  var paper = 'A4';
  var landscape = false;
  var width = '210';
  var height = '297';
  var pages = '1';

  final options = await showDialog<({Size size, int pages})>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(l10n.createBlankPdf),
        scrollable: true,
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: paper,
                isExpanded: true,
                decoration: InputDecoration(labelText: l10n.paper),
                items: [
                  for (final name in [..._paperSizes.keys, 'custom'])
                    DropdownMenuItem(
                      value: name,
                      child: Text(switch (name) {
                        'letter' => l10n.letterPaper,
                        'custom' => l10n.customPaper,
                        _ => name,
                      }),
                    ),
                ],
                onChanged: (value) => setState(() => paper = value!),
              ),
              DropdownButtonFormField<bool>(
                initialValue: landscape,
                isExpanded: true,
                decoration: InputDecoration(labelText: l10n.orientation),
                items: [
                  DropdownMenuItem(value: false, child: Text(l10n.portrait)),
                  DropdownMenuItem(value: true, child: Text(l10n.landscape)),
                ],
                onChanged: (value) => setState(() => landscape = value!),
              ),
              if (paper == 'custom') ...[
                TextFormField(
                  key: const Key('blank-pdf-width'),
                  initialValue: width,
                  decoration: InputDecoration(labelText: l10n.widthMm),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: (value) => _validateDimension(value, l10n),
                  onChanged: (value) => width = value,
                ),
                TextFormField(
                  key: const Key('blank-pdf-height'),
                  initialValue: height,
                  decoration: InputDecoration(labelText: l10n.heightMm),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: (value) => _validateDimension(value, l10n),
                  onChanged: (value) => height = value,
                ),
              ],
              TextFormField(
                key: const Key('blank-pdf-pages'),
                initialValue: pages,
                decoration: InputDecoration(labelText: l10n.pageCount),
                keyboardType: TextInputType.number,
                validator: (value) {
                  final count = int.tryParse(value?.trim() ?? '', radix: 10);
                  if (count == null || count < 1 || count > _maxPages) {
                    return l10n.blankPdfPageRange(_maxPages);
                  }
                  return null;
                },
                onChanged: (value) => pages = value,
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            onPressed: () {
              if (!form.currentState!.validate()) {
                return;
              }
              final size =
                  _paperSizes[paper] ??
                  Size(double.parse(width.trim()), double.parse(height.trim()));
              final short = size.shortestSide * _pointsPerMillimeter;
              final long = size.longestSide * _pointsPerMillimeter;
              Navigator.of(context).pop((
                size: landscape ? Size(long, short) : Size(short, long),
                pages: int.parse(pages.trim(), radix: 10),
              ));
            },
            child: Text(l10n.create),
          ),
        ],
      ),
    ),
  );
  if (options == null || !context.mounted) {
    return null;
  }
  return create != null
      ? create(options.size, options.pages)
      : _createBlankPdf(options.size, options.pages, l10n.blankPdfFileName);
}

String? _validateDimension(String? value, AppLocalizations l10n) {
  final mm = double.tryParse(value?.trim() ?? '');
  if (mm == null || !mm.isFinite || mm < 1 || mm > _maxMillimeters) {
    return l10n.blankPdfDimensionRange(_maxMillimeters);
  }
  return null;
}

Future<PickedDocument> _createBlankPdf(
  Size size,
  int pageCount,
  String fileName,
) async {
  final library = await conversionLibraryRoot();
  final stage = await library.createTemp('.blank-pdf-');
  try {
    final path = '${stage.path}/document.pdf';
    final session = await EditorSession.createBlank(
      width: size.width,
      height: size.height,
      pageCount: pageCount,
      workspace: stage.path,
    );
    try {
      await session.save(path: path);
    } finally {
      session.dispose();
    }
    await requireValidSavedPdf(path, pageCount, validateSavedPdf);
    final store = LibraryStore(IoLibraryFileSystem(library));
    final relative = await store.importPdf(path, '', fileName);
    return PickedDocument(
      documentKey: File('${library.path}/$relative').uri.toString(),
      displayName: relative,
    );
  } finally {
    await stage.delete(recursive: true);
  }
}
