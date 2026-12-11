import 'package:flutter/services.dart';

const maxIncomingDocuments = 20;

class IncomingDocument {
  const IncomingDocument({
    this.documentKey,
    this.displayName = '',
    this.mimeType = '',
    this.readOnly = false,
    this.errorCode,
  });

  final String? documentKey;
  final String displayName;
  final String mimeType;
  final bool readOnly;
  final String? errorCode;
}

abstract interface class IncomingDocumentsApi {
  Future<List<IncomingDocument>> takePending();
  void setIncomingHandler(
    Future<void> Function(List<IncomingDocument>) handler,
  );
  void clearIncomingHandler();
}

class IncomingDocuments implements IncomingDocumentsApi {
  const IncomingDocuments();

  static const _channel = MethodChannel('pdfnoapp/incoming');

  @override
  Future<List<IncomingDocument>> takePending() async {
    final pending = await _channel.invokeListMethod<Map<Object?, Object?>>(
      'takePending',
    );
    return [for (final value in pending ?? const []) _decode(value)];
  }

  @override
  void setIncomingHandler(
    Future<void> Function(List<IncomingDocument>) handler,
  ) {
    _channel.setMethodCallHandler((call) async {
      if (call.method != 'incoming') return;
      final arguments = call.arguments;
      if (arguments is List<Object?>) {
        await handler([
          for (final value in arguments)
            if (value is Map<Object?, Object?>) _decode(value),
        ]);
      } else if (arguments is Map<Object?, Object?>) {
        await handler([_decode(arguments)]);
      }
    });
  }

  @override
  void clearIncomingHandler() => _channel.setMethodCallHandler(null);

  static IncomingDocument _decode(Map<Object?, Object?> value) =>
      IncomingDocument(
        documentKey: value['documentKey'] as String?,
        displayName: value['displayName'] as String? ?? '',
        mimeType: value['mimeType'] as String? ?? '',
        readOnly: value['readOnly'] as bool? ?? false,
        errorCode: value['errorCode'] as String?,
      );
}
