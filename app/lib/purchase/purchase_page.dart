import 'package:material_ui/material_ui.dart';

import 'purchase_controller.dart';
import 'purchase_gateway.dart';

class PurchasePage extends StatelessWidget {
  const PurchasePage({super.key, required this.controller});

  final PurchaseController? controller;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      toolbarHeight: MediaQuery.textScalerOf(context).scale(20) >= 30
          ? 96
          : null,
      titleTextStyle: Theme.of(context).textTheme.titleMedium,
      title: const Text('広告削除と応援'),
    ),
    body: SafeArea(
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560),
          child: controller == null
              ? const Padding(
                  padding: EdgeInsets.all(24),
                  child: Text('購入機能を利用できません。'),
                )
              : AnimatedBuilder(
                  animation: controller!,
                  builder: (context, _) =>
                      _PurchaseContents(controller: controller!),
                ),
        ),
      ),
    ),
  );
}

class _PurchaseContents extends StatelessWidget {
  const _PurchaseContents({required this.controller});

  final PurchaseController controller;

  Widget _purchaseButton(
    BuildContext context, {
    required String productId,
    required String label,
  }) {
    final product = controller.product(productId);
    final purchased =
        productId == PurchaseProductIds.removeAds &&
        controller.isAdRemovalPurchased;
    final enabled = !purchased && controller.canPurchase(productId);
    final text = purchased
        ? '広告削除済み'
        : product == null
        ? label
        : '$label（${product.price}）';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SizedBox(
          width: double.infinity,
          child: FilledButton(
            onPressed: enabled ? () => controller.purchase(productId) : null,
            child: Text(text, textAlign: TextAlign.center),
          ),
        ),
        if (!purchased && product == null)
          Padding(
            padding: const EdgeInsets.only(top: 4, bottom: 8),
            child: Text(
              controller.unavailableReason(productId),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => ListView(
    padding: const EdgeInsets.all(16),
    children: [
      Text('広告を削除', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 8),
      const Text('一度の購入で広告を永久に非表示にします。'),
      const SizedBox(height: 12),
      _purchaseButton(
        context,
        productId: PurchaseProductIds.removeAds,
        label: '広告を削除',
      ),
      const SizedBox(height: 24),
      Text('購入を復元', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 8),
      const Text('以前購入した広告削除を確認します。応援（チップ）は復元対象外です。'),
      const SizedBox(height: 8),
      OutlinedButton.icon(
        onPressed: controller.restorePurchases,
        icon: const Icon(Icons.restore),
        label: const Text('購入を復元'),
      ),
      const SizedBox(height: 24),
      Text('応援する（チップ）', style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 8),
      const Text('機能は増えません。開発の応援としてのお支払いです。'),
      const SizedBox(height: 12),
      _purchaseButton(
        context,
        productId: PurchaseProductIds.supportSmall,
        label: '応援（小）',
      ),
      _purchaseButton(
        context,
        productId: PurchaseProductIds.supportMedium,
        label: '応援（中）',
      ),
      _purchaseButton(
        context,
        productId: PurchaseProductIds.supportLarge,
        label: '応援（大）',
      ),
      if (controller.message case final message?) ...[
        const SizedBox(height: 12),
        Semantics(liveRegion: true, child: Text(message)),
      ],
    ],
  );
}
