import 'incoming_documents.dart';

class FakeIncomingDocuments implements IncomingDocumentsApi {
  List<IncomingDocument> pending = [];
  Future<void> Function(List<IncomingDocument>)? _handler;

  @override
  Future<List<IncomingDocument>> takePending() async {
    final result = pending;
    pending = [];
    return result;
  }

  @override
  void setIncomingHandler(
    Future<void> Function(List<IncomingDocument>) handler,
  ) {
    _handler = handler;
  }

  @override
  void clearIncomingHandler() => _handler = null;

  Future<void> emit(IncomingDocument document) => emitBatch([document]);

  Future<void> emitBatch(List<IncomingDocument> documents) async {
    await _handler?.call(documents);
  }
}
