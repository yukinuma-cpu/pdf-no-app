import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:pdf_no_app/src/rust/api/forms_api.dart';

import 'acceptance_support.dart';
import 'test_pdfs.g.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initRust);

  testWidgets('AcroForm input survives saving and reopening', (tester) async {
    final directory = await Directory.systemTemp.createTemp('acroform-');
    try {
      final input = File('${directory.path}/input.pdf');
      await input.writeAsBytes(base64Decode(acroformPdfBase64));
      final output = '${directory.path}/output.pdf';
      final editing = await FormSession.open(path: input.path);
      try {
        await editing.setText(name: 'name', value: '日本語𠮷');
        await editing.setChecked(name: 'consent', on_: true);
        await editing.setRadio(name: 'delivery', exportValue: 'Post');
        await editing.setChoice(name: 'region', values: ['west']);
        await editing.save(path: output);
      } finally {
        editing.dispose();
      }
      final reopened = await FormSession.open(path: output);
      try {
        final fields = {
          for (final field in await reopened.fields()) field.name: field,
        };
        expect(fields['name']?.textValue, '日本語𠮷');
        expect(fields['consent']?.checked, true);
        expect(fields['delivery']?.selected, ['Post']);
        expect(fields['region']?.selected, ['west']);
      } finally {
        reopened.dispose();
      }
    } finally {
      await directory.delete(recursive: true);
    }
  }, timeout: const Timeout(Duration(seconds: 60)));
}
