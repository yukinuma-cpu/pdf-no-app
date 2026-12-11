import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:pdf_no_app/home/home_layout.dart';
import 'package:pdf_no_app/home/settings_store.dart';

void main() {
  test('purchase state persists across settings-store instances', () async {
    final directory = await Directory.systemTemp.createTemp('purchase-state-');
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}\\settings.json');
    final first = JsonSettingsStore(file);
    await first.savePurchaseSettings(
      PurchaseSettings(
        adRemovalPurchased: true,
        processedTransactionIds: {'purchase:ad-1', 'purchase:tip-2'},
      ),
    );

    final loaded = await JsonSettingsStore(file).loadPurchaseSettings();
    expect(loaded.adRemovalPurchased, isTrue);
    expect(loaded.processedTransactionIds, {'purchase:ad-1', 'purchase:tip-2'});
    expect(await first.loadHomeLayout(), HomeLayout.defaults);
  });
}
