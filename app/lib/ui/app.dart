import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../src/rust/api/core_api.dart' as core;
import '../workspace/workspace.dart';
import 'workspace_view.dart';

class PdfNoApp extends StatelessWidget {
  const PdfNoApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'PDFのアプリ',
      theme: ThemeData(
        colorSchemeSeed: const Color(0xFF2F6FDE),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorSchemeSeed: const Color(0xFF2F6FDE),
        brightness: Brightness.dark,
        useMaterial3: true,
      ),
      home: const HomePage(),
    );
  }
}

/// ホーム画面（初期状態はシンプル。項目のカスタマイズは M1 で実装）。
/// 広告はホーム画面のバナーのみ（R1 で実装。閲覧・編集画面には出さない）。
class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final IdGen _ids = counterIdGen('id');
  late Workspace _workspace = Workspace.empty(_ids);

  Future<void> _openFiles() async {
    final result = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['pdf'],
    );
    final paths = result.map((f) => f.path).whereType<String>().toList();
    if (paths.isEmpty || !mounted) return;
    setState(() => _workspace = _workspace.openDocuments(paths, _ids));
    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => WorkspacePage(
          initial: _workspace,
          ids: _ids,
          onChanged: (w) => _workspace = w,
        ),
      ),
    );
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final openCount = _workspace.allViews.length;
    return Scaffold(
      appBar: AppBar(title: const Text('PDFのアプリ')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          FilledButton.icon(
            key: const Key('open-files'),
            onPressed: _openFiles,
            icon: const Icon(Icons.folder_open),
            label: const Text('PDFを開く（複数選択可）'),
          ),
          if (openCount > 0) ...[
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => WorkspacePage(
                    initial: _workspace,
                    ids: _ids,
                    onChanged: (w) => _workspace = w,
                  ),
                ),
              ),
              icon: const Icon(Icons.tab),
              label: Text('ワークスペースに戻る（$openCount タブ）'),
            ),
          ],
          const SizedBox(height: 24),
          Text(
            core.coreInfo(),
            key: const Key('core-info'),
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    );
  }
}
