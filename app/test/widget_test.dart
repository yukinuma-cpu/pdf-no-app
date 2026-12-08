import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/workspace/workspace.dart';

// UI ウィジェットテストは Rust ライブラリのロードが必要なため integration_test 側で行う。
// ここでは純 Dart のモデル層のみ（workspace_test.dart）。
void main() {
  test('workspace starts empty', () {
    final w = Workspace.empty(counterIdGen());
    expect(w.allViews, isEmpty);
  });
}
