import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/platform/fake_file_access.dart';
import 'package:pdf_no_app/platform/file_access.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  const channel = MethodChannel('pdfnoapp/file_access');
  const access = FileAccess();
  const key = 'content://provider/document/123';

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'checks write access and sends export and expected-original paths',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return call.method == 'canWrite' ? false : null;
      });
      expect(await access.canWrite(key), isFalse);
      await access.exportPdf('/tmp/extracted.pdf');
      await access.writeBack(
        key,
        '/tmp/edited.pdf',
        expectedOriginal: '/tmp/original.pdf',
      );
      expect(calls.map((call) => [call.method, call.arguments]), [
        [
          'canWrite',
          {'documentKey': key},
        ],
        [
          'exportPdf',
          {'sourcePath': '/tmp/extracted.pdf'},
        ],
        [
          'writeBack',
          {
            'documentKey': key,
            'sourcePath': '/tmp/edited.pdf',
            'expectedOriginal': '/tmp/original.pdf',
          },
        ],
      ]);
    },
  );

  test('encodes every channel call and decodes typed responses', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return switch (call.method) {
        'pickPdfs' => [
          {'documentKey': key, 'displayName': 'a.pdf', 'size': 42},
          {'documentKey': 'other', 'displayName': 'b.pdf'},
        ],
        'openForRead' => {'path': '/proc/self/fd/19', 'handleId': 'handle'},
        'isAccessible' => true,
        'persistedDocumentKeys' => [key],
        _ => null,
      };
    });

    final picked = await access.pickPdfs(multiple: false);
    expect(picked.first.documentKey, key);
    expect(picked.first.displayName, 'a.pdf');
    expect(picked.first.size, 42);
    expect(picked.last.size, isNull);
    await access.pickPdfs();
    final opened = await access.openForRead(key);
    expect(opened.path, '/proc/self/fd/19');
    expect(opened.handleId, 'handle');
    await access.close(opened.handleId);
    expect(await access.isAccessible(key), isTrue);
    await access.writeBack(key, '/tmp/work.pdf');
    expect(
      await access.recoverWriteBack(key),
      WriteBackRecoveryResult.resolved,
    );
    expect(await access.persistedDocumentKeys(), [key]);
    await access.forget(key);

    expect(calls.map((call) => [call.method, call.arguments]), [
      [
        'pickPdfs',
        {'multiple': false},
      ],
      [
        'pickPdfs',
        {'multiple': true},
      ],
      [
        'openForRead',
        {'documentKey': key},
      ],
      [
        'close',
        {'handleId': 'handle'},
      ],
      [
        'isAccessible',
        {'documentKey': key},
      ],
      [
        'writeBack',
        {'documentKey': key, 'sourcePath': '/tmp/work.pdf'},
      ],
      [
        'recoverWriteBack',
        {'documentKey': key},
      ],
      ['persistedDocumentKeys', null],
      [
        'forget',
        {'documentKey': key},
      ],
    ]);
  });

  for (final code in [
    'permission_lost',
    'not_found',
    'io_error',
    'verify_failed',
    'original_changed',
    'needs_review',
    'cancelled',
  ]) {
    test('preserves the native $code error', () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        throw PlatformException(code: code, message: 'Native message');
      });
      final result = switch (code) {
        'cancelled' => access.pickPdfs(),
        'verify_failed' ||
        'original_changed' ||
        'needs_review' => access.writeBack(key, '/tmp/work.pdf'),
        _ => access.openForRead(key),
      };
      await expectLater(
        result,
        throwsA(
          isA<PlatformException>()
              .having((error) => error.code, 'code', code)
              .having((error) => error.message, 'message', 'Native message'),
        ),
      );
    });
  }

  test('decodes review and propagates errors from recovery', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'recoverWriteBack');
      expect(call.arguments, {'documentKey': key});
      return 'needs_review';
    });
    expect(
      await access.recoverWriteBack(key),
      WriteBackRecoveryResult.needsReview,
    );

    messenger.setMockMethodCallHandler(channel, (_) async {
      throw PlatformException(code: 'permission_lost');
    });
    await expectLater(
      access.recoverWriteBack(key),
      throwsA(hasCode('permission_lost')),
    );
  });

  test(
    'requests a verified backup copy without opening the original',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'copyWriteBackBackup');
        expect(call.arguments, {
          'documentKey': key,
          'directory': '/tmp/recovery',
        });
        return true;
      });
      expect(await access.copyWriteBackBackup(key, '/tmp/recovery'), isTrue);

      messenger.setMockMethodCallHandler(channel, (_) async => false);
      expect(await access.copyWriteBackBackup(key, '/tmp/recovery'), isFalse);
    },
  );

  test('preserves needs_review when native forget protects a backup', () async {
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'forget');
      expect(call.arguments, {'documentKey': key});
      throw PlatformException(code: 'needs_review');
    });
    await expectLater(access.forget(key), throwsA(hasCode('needs_review')));
  });

  test('fake keeps content and access while recovery needs review', () async {
    final fake = FakeFileAccess()
      ..nextSelection = const [
        PickedDocument(documentKey: key, displayName: 'a.pdf'),
      ]
      ..selectionPaths[key] = '/original.pdf'
      ..files['/original.pdf'] = Uint8List.fromList([1])
      ..files['/work.pdf'] = Uint8List.fromList([2])
      ..pendingWriteBackReviews.add(key);
    await fake.pickPdfs();

    expect(
      await fake.recoverWriteBack(key),
      WriteBackRecoveryResult.needsReview,
    );
    await expectLater(
      fake.writeBack(key, '/work.pdf'),
      throwsA(hasCode('needs_review')),
    );
    await expectLater(fake.forget(key), throwsA(hasCode('needs_review')));
    expect(fake.files['/original.pdf'], [1]);
    expect(await fake.persistedDocumentKeys(), [key]);
  });

  test(
    'fake models selection, independent handles, saves and forgetting',
    () async {
      final fake = FakeFileAccess()
        ..nextSelection = const [
          PickedDocument(documentKey: key, displayName: 'a.pdf'),
          PickedDocument(documentKey: 'other', displayName: 'b.pdf'),
        ]
        ..selectionPaths[key] = '/original.pdf'
        ..files['/original.pdf'] = Uint8List.fromList([1])
        ..files['/source.pdf'] = Uint8List.fromList([2, 3]);

      expect(await fake.pickPdfs(multiple: false), hasLength(1));
      expect(await fake.persistedDocumentKeys(), [key]);
      expect(await fake.isAccessible(key), isTrue);
      final first = await fake.openForRead(key);
      final second = await fake.openForRead(key);
      expect(first.path, '/original.pdf');
      expect(second.handleId, isNot(first.handleId));
      await fake.close(first.handleId);
      await fake.close(first.handleId);
      expect(fake.openHandles.keys, [second.handleId]);

      await fake.writeBack(key, '/source.pdf');
      fake.files['/source.pdf']![0] = 0;
      expect(fake.files[first.path], [2, 3]);
      expect(
        await fake.recoverWriteBack(key),
        WriteBackRecoveryResult.resolved,
      );
      fake.files.remove(first.path);
      expect(await fake.isAccessible(key), isFalse);
      await expectLater(fake.openForRead(key), throwsA(hasCode('not_found')));
      await fake.close(second.handleId);
      await fake.forget(key);
      expect(await fake.persistedDocumentKeys(), isEmpty);
      await expectLater(
        fake.openForRead(key),
        throwsA(hasCode('permission_lost')),
      );
      await expectLater(fake.pickPdfs(), throwsA(hasCode('cancelled')));
    },
  );
}

Matcher hasCode(String code) =>
    isA<PlatformException>().having((error) => error.code, 'code', code);
