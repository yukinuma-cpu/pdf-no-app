import 'package:flutter/widgets.dart';
import 'package:material_ui/material_ui.dart';

import 'src/rust/frb_generated.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await RustLib.init();
  runApp(const PdfNoApp());
}
