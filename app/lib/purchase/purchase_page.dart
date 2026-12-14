import 'package:material_ui/material_ui.dart';

import 'purchase_controller.dart';
import 'purchase_gateway.dart';

import '../l10n/app_localizations.dart';

class PurchasePage extends StatelessWidget {
  const PurchasePage({super.key, required this.controller});

  final PurchaseController? controller;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: MediaQuery.textScalerOf(context).scale(20) >= 30
            ? 96
            : null,
        titleTextStyle: Theme.of(context).textTheme.titleMedium,
        title: Text(
          l10n.purchasePageTitle,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 560),
            child: controller == null
                ? Padding(
                    padding: const EdgeInsets.all(24),
                    child: Text(l10n.purchaseServiceUnavailable),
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
}

class _PurchaseContents extends StatelessWidget {
  const _PurchaseContents({required this.controller});

  final PurchaseController controller;

  Widget _purchaseButton(
    BuildContext context, {
    required String productId,
    required String label,
  }) {
    final l10n = AppLocalizations.of(context);
    final product = controller.product(productId);
    final purchased =
        productId == PurchaseProductIds.removeAds &&
        controller.isAdRemovalPurchased;
    final enabled = !purchased && controller.canPurchase(productId);
    final text = purchased
        ? l10n.adsRemoved
        : product == null
        ? label
        : l10n.purchaseLabelPrice(label, product.price);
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
              _purchaseMessage(l10n, controller.unavailableReason(productId)),
              style: Theme.of(context).textTheme.bodySmall,
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text(l10n.removeAds, style: Theme.of(context).textTheme.titleLarge),
        const SizedBox(height: 8),
        Text(l10n.removeAdsDetails),
        const SizedBox(height: 12),
        _purchaseButton(
          context,
          productId: PurchaseProductIds.removeAds,
          label: l10n.removeAds,
        ),
        const SizedBox(height: 24),
        Text(
          l10n.restorePurchases,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(l10n.restorePurchasesDetails),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: controller.restorePurchases,
          icon: const Icon(Icons.restore),
          label: Text(l10n.restorePurchases),
        ),
        const SizedBox(height: 24),
        Text(
          l10n.supportWithTip,
          style: Theme.of(context).textTheme.titleLarge,
        ),
        const SizedBox(height: 8),
        Text(l10n.tipDetails),
        const SizedBox(height: 12),
        _purchaseButton(
          context,
          productId: PurchaseProductIds.supportSmall,
          label: l10n.smallTip,
        ),
        _purchaseButton(
          context,
          productId: PurchaseProductIds.supportMedium,
          label: l10n.mediumTip,
        ),
        _purchaseButton(
          context,
          productId: PurchaseProductIds.supportLarge,
          label: l10n.largeTip,
        ),
        if (controller.message case final message?) ...[
          const SizedBox(height: 12),
          Semantics(
            liveRegion: true,
            child: Text(_purchaseMessage(l10n, message)),
          ),
        ],
      ],
    );
  }
}

String _purchaseMessage(
  AppLocalizations l10n,
  PurchaseMessages message,
) => switch (message) {
  PurchaseMessages.unavailable => l10n.purchaseStatusUnavailable,
  PurchaseMessages.missingProduct => l10n.purchaseStatusMissingProduct,
  PurchaseMessages.queryFailed => l10n.purchaseStatusQueryFailed,
  PurchaseMessages.purchaseFailed => l10n.purchaseStatusPurchaseFailed,
  PurchaseMessages.restoreFailed => l10n.purchaseStatusRestoreFailed,
  PurchaseMessages.settingsLoadFailed => l10n.purchaseStatusSettingsLoadFailed,
  PurchaseMessages.adRemovalRevoked => l10n.purchaseStatusAdRemovalRevoked,
  PurchaseMessages.restoreRequired => l10n.purchaseStatusRestoreRequired,
  PurchaseMessages.loadingPrices => l10n.purchaseStatusLoadingPrices,
  PurchaseMessages.purchaseUnavailable =>
    l10n.purchaseStatusPurchaseUnavailable,
  PurchaseMessages.connectingToStore => l10n.purchaseStatusConnectingToStore,
  PurchaseMessages.purchaseLaunchFailed =>
    l10n.purchaseStatusPurchaseLaunchFailed,
  PurchaseMessages.checkingPurchases => l10n.purchaseStatusCheckingPurchases,
  PurchaseMessages.restoreCanceled => l10n.purchaseStatusRestoreCanceled,
  PurchaseMessages.adRemovalActive => l10n.purchaseStatusAdRemovalActive,
  PurchaseMessages.noAdRemovalToRestore ||
  PurchaseMessages.tipsCannotBeRestored =>
    l10n.purchaseStatusNoAdRemovalToRestore,
  PurchaseMessages.settingsSaveFailed => l10n.purchaseStatusSettingsSaveFailed,
  PurchaseMessages.pending => l10n.purchaseStatusPending,
  PurchaseMessages.canceled => l10n.purchaseStatusCanceled,
  PurchaseMessages.tipRestoreUnsupported =>
    l10n.purchaseStatusTipsCannotBeRestored,
  PurchaseMessages.adRemovalSaveFailed =>
    l10n.purchaseStatusAdRemovalSaveFailed,
  PurchaseMessages.purchaseSaveFailed => l10n.purchaseStatusPurchaseSaveFailed,
  PurchaseMessages.adRemovalRestored => l10n.purchaseStatusAdRemovalRestored,
  PurchaseMessages.adRemovalEnabled => l10n.purchaseStatusAdRemovalEnabled,
  PurchaseMessages.thankYou => l10n.purchaseStatusThankYou,
};
