// すべての結合テストを 1 回のアプリ起動で実行するエントリ。
// iOS シミュレータではファイルごとにアプリを起動し直すと、次のファイルの読み込みで
// ハングすることがある（2026-12-09〜10 に繰り返し発生）。実機テスト（Firebase Test Lab /
// BrowserStack）でも起動回数と所要時間を減らせる。
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';

import 'annotation_save_test.dart' as annotation_save;
import 'file_access_test.dart' as file_access;
import 'font_build_responsiveness_test.dart' as font_build;
import 'forms_test.dart' as forms;
import 'history_flow_test.dart' as history_flow;
import 'home_acceptance_test.dart' as home_acceptance;
import 'password_pdf_test.dart' as password_pdf;
import 'render_corpus_test.dart' as render_corpus;
import 'simple_test.dart' as simple;
import 'viewer_test.dart' as viewer;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Before anything else needs a CJK font, so the build starts from scratch.
  group('font_build', font_build.main);
  group('simple', simple.main);
  group('annotation_save', annotation_save.main);
  group('file_access', file_access.main);
  group('forms', forms.main);
  group('home_acceptance', home_acceptance.main);
  group('history_flow', history_flow.main);
  group('viewer', viewer.main);
  group('password_pdf', password_pdf.main);
  group('render_corpus', render_corpus.main);
}
