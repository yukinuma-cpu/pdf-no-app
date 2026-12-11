import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf_no_app/ocr/ocr_adapter.dart';

const _enabled = bool.fromEnvironment('OCR_EVAL');
const _datasetDirOverride = String.fromEnvironment('OCR_EVAL_DIR');
const _maxLogChunkChars = 600;

Future<Directory> _resolveDatasetDir() async {
  if (_datasetDirOverride.isNotEmpty) {
    return Directory(_datasetDirOverride);
  }
  final cache = await getTemporaryDirectory();
  return Directory('${cache.path}/ocr-eval');
}

void _emitSample(String id, Map<String, Object?> payload) {
  final encoded = base64Encode(utf8.encode(jsonEncode(payload)));
  if (encoded.length <= _maxLogChunkChars) {
    // ignore: avoid_print
    print('OCR_POC_SAMPLE $encoded');
    return;
  }
  final total = (encoded.length + _maxLogChunkChars - 1) ~/ _maxLogChunkChars;
  for (var i = 0; i < total; i++) {
    final start = i * _maxLogChunkChars;
    final end = start + _maxLogChunkChars > encoded.length
        ? encoded.length
        : start + _maxLogChunkChars;
    final chunk = encoded.substring(start, end);
    // ignore: avoid_print
    print('OCR_POC_SAMPLE_CHUNK $id $i $total $chunk');
  }
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const adapter = PlatformOcrAdapter();

  testWidgets(
    'recognizes all OCR evaluation dataset samples',
    (tester) async {
      final availability = await adapter.availability();
      final availReason =
          'OCR must be ready '
          '(state=${availability.state}, reason=${availability.reason}, '
          'errorCode=${availability.errorCode})';
      expect(availability.state, OcrState.ready, reason: availReason);

      final datasetDir = await _resolveDatasetDir();
      final manifestFile = File('${datasetDir.path}/manifest.json');
      final manifestExists = await manifestFile.exists();
      final manifestReason = 'Manifest not found at ${manifestFile.path}';
      expect(manifestExists, isTrue, reason: manifestReason);

      final rawManifest = jsonDecode(await manifestFile.readAsString());
      expect(rawManifest, isA<Map<String, Object?>>());
      final manifest = rawManifest as Map<String, Object?>;
      final rawSamples = manifest['samples'];
      expect(rawSamples, isA<List<Object?>>());
      final sampleList = rawSamples as List<Object?>;
      expect(sampleList, isNotEmpty, reason: 'Manifest contains no samples');

      final failures = <String>[];
      var processed = 0;
      for (final rawSample in sampleList) {
        final sample = rawSample as Map<String, Object?>;
        final id = sample['id'] as String;
        final era = sample['era'] as String? ?? 'unknown';
        final category = sample['category'] as String? ?? 'unknown';
        final imageRelPath = sample['image'] as String;
        final imageFile = File('${datasetDir.path}/$imageRelPath');
        if (!await imageFile.exists()) {
          failures.add('$id: missing image ${imageFile.path}');
          continue;
        }
        try {
          final result = await adapter.recognize(imageFile.path);
          final actual = result.blocks.map((block) => block.text).join('\n');
          final payload = <String, Object?>{
            'id': id,
            'actual': actual,
            'era': era,
            'category': category,
          };
          _emitSample(id, payload);
          processed++;
        } catch (error) {
          failures.add('$id: $error');
        }
      }

      final summary =
          'OCR_EVAL_SUMMARY processed=$processed '
          'total=${sampleList.length} failures=${failures.length}';
      // ignore: avoid_print
      print(summary);
      final joinedFailures = failures.join('; ');
      expect(failures, isEmpty, reason: 'OCR failed: $joinedFailures');
      expect(processed, sampleList.length);
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 15)),
  );
}
