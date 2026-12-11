import 'dart:io';

import 'package:material_ui/material_ui.dart';

import '../editor/page_edit_files.dart';
import '../library/library_store.dart';
import '../platform/file_access.dart';
import '../src/rust/api/editor_api.dart';
import 'image_pdf_page.dart' show conversionLibraryRoot;

const _maxPages = 1000;
const _maxMillimeters = 5080;
const _pointsPerMillimeter = 72 / 25.4;
const _paperSizes = <String, Size>{
  'A4': Size(210, 297),
  'A5': Size(148, 210),
  'B5': Size(182, 257),
  'レター': Size(215.9, 279.4),
};

typedef BlankPdfBuilder = Future<PickedDocument> Function(
  Size sizeInPoints,
  int pageCount,
);

Future<PickedDocument?> chooseAndCreateBlankPdf(
  BuildContext context, {
  BlankPdfBuilder create = _createBlankPdf,
}) async {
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
        title: const Text('白紙の PDF を作成'),
        scrollable: true,
        content: Form(
          key: form,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              DropdownButtonFormField<String>(
                initialValue: paper,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '用紙'),
                items: [
                  for (final name in [..._paperSizes.keys, 'カスタム'])
                    DropdownMenuItem(value: name, child: Text(name)),
                ],
                onChanged: (value) => setState(() => paper = value!),
              ),
              DropdownButtonFormField<bool>(
                initialValue: landscape,
                isExpanded: true,
                decoration: const InputDecoration(labelText: '向き'),
                items: const [
                  DropdownMenuItem(value: false, child: Text('縦')),
                  DropdownMenuItem(value: true, child: Text('横')),
                ],
                onChanged: (value) => setState(() => landscape = value!),
              ),
              if (paper == 'カスタム') ...[
                TextFormField(
                  key: const Key('blank-pdf-width'),
                  initialValue: width,
                  decoration: const InputDecoration(labelText: '幅 (mm)'),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: _validateDimension,
                  onChanged: (value) => width = value,
                ),
                TextFormField(
                  key: const Key('blank-pdf-height'),
                  initialValue: height,
                  decoration: const InputDecoration(labelText: '高さ (mm)'),
                  keyboardType: const TextInputType.numberWithOptions(
                    decimal: true,
                  ),
                  validator: _validateDimension,
                  onChanged: (value) => height = value,
                ),
              ],
              TextFormField(
                key: const Key('blank-pdf-pages'),
                initialValue: pages,
                decoration: const InputDecoration(labelText: 'ページ数'),
                keyboardType: TextInputType.number,
                validator: (value) {
                  final count = int.tryParse(value?.trim() ?? '', radix: 10);
                  if (count == null || count < 1 || count > _maxPages) {
                    return '1〜$_maxPagesの整数を入力してください。';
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
            child: const Text('キャンセル'),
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
            child: const Text('作成'),
          ),
        ],
      ),
    ),
  );
  if (options == null || !context.mounted) {
    return null;
  }
  return create(options.size, options.pages);
}

String? _validateDimension(String? value) {
  final mm = double.tryParse(value?.trim() ?? '');
  if (mm == null || !mm.isFinite || mm < 1 || mm > _maxMillimeters) {
    return '1〜$_maxMillimeters mmで入力してください。';
  }
  return null;
}

Future<PickedDocument> _createBlankPdf(Size size, int pageCount) async {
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
    final relative = await store.importPdf(path, '', '白紙.pdf');
    return PickedDocument(
      documentKey: File('${library.path}/$relative').uri.toString(),
      displayName: relative,
    );
  } finally {
    await stage.delete(recursive: true);
  }
}
