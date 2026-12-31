import 'package:flutter/material.dart';
import 'package:get/get.dart';
import '../services/sync_service.dart';
import '../../utils/app_theme.dart';
import '../../widgets/custom_button.dart';
import '../../widgets/custom_text.dart';

class PendingSyncScreen extends StatelessWidget {
  const PendingSyncScreen({super.key});

  VerifierSyncService get _s => Get.find<VerifierSyncService>();

  Future<void> _runSync() async {
    final result = await _s.syncAll(ignoreBackoff: true);
    if (result.offline) {
      Get.snackbar("Offline", "No internet — will sync when connection returns",
          backgroundColor: Colors.orange, colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM);
    } else if (result.success > 0) {
      Get.snackbar("Synced", "${result.success} record(s) uploaded",
          backgroundColor: AppTheme.successGreen, colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM);
    } else if (result.failed > 0) {
      Get.snackbar("Partial", "${result.failed} record(s) failed, will retry",
          backgroundColor: AppTheme.errorRed, colorText: Colors.white,
          snackPosition: SnackPosition.BOTTOM);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.backgroundDark,
      appBar: AppBar(
        backgroundColor: AppTheme.backgroundDark,
        foregroundColor: AppTheme.textLight,
        title: CustomText.heading('OFFLINE SYNC QUEUE',
            fontSize: 16, letterSpacing: 1.5, color: AppTheme.textLight),
      ),
      body: Obx(() {
        final items = _s.pending.toList();
        final lastSync = _s.lastSyncTime.value;
        final lastError = _s.lastSyncError.value;
        final recovered = _s.recoveredCount.value;
        if (items.isEmpty) {
          return Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(Icons.cloud_done, size: 60, color: AppTheme.successGreen),
                const SizedBox(height: 12),
                CustomText.regular(
                    _s.queueError.value
                        ? 'Cannot read queue. Check device storage.'
                        : _s.isSyncing.value
                            ? 'Checking device…'
                            : 'All records synced',
                    fontSize: 15,
                    color: AppTheme.textLight),
                if (lastSync.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  CustomText.regular('Last check: $lastSync',
                      fontSize: 12, color: AppTheme.textMuted),
                ],
                const SizedBox(height: 20),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 40),
                  child: CustomButton(
                    text: 'CHECK & MATCH STORAGE',
                    isLoading: _s.isSyncing.value,
                    backgroundColor: AppTheme.primaryNeon,
                    textColor: AppTheme.backgroundDark,
                    onPressed: _runSync,
                  ),
                ),
              ],
            ),
          );
        }
        return Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  CustomButton(
                    text: 'SYNC ${items.length} RECORD(S) NOW',
                    isLoading: _s.isSyncing.value,
                    backgroundColor: AppTheme.primaryNeon,
                    textColor: AppTheme.backgroundDark,
                    onPressed: _runSync,
                  ),
                  if (lastSync.isNotEmpty ||
                      lastError.isNotEmpty ||
                      recovered > 0) ...[
                    const SizedBox(height: 10),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppTheme.surfaceDark,
                        borderRadius: BorderRadius.circular(8),
                        border: Border.all(
                          color: (lastError.isNotEmpty
                                  ? AppTheme.errorRed
                                  : AppTheme.primaryNeon)
                              .withOpacity(0.35),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (lastSync.isNotEmpty)
                            CustomText.regular('Last auto-sync: $lastSync',
                                fontSize: 11, color: AppTheme.textMuted),
                          if (recovered > 0)
                            CustomText.regular(
                                'Matched from internal storage: $recovered',
                                fontSize: 11,
                                color: AppTheme.primaryNeon),
                          if (lastError.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: CustomText.regular(lastError,
                                  fontSize: 11, color: AppTheme.errorRed),
                            ),
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: ListView.separated(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: items.length,
                separatorBuilder: (_, __) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final r = items[i];
                  final err = _s.itemErrors[r.clientSyncId];
                  return Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: AppTheme.surfaceDark,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                          color: (err != null ? AppTheme.errorRed : Colors.amber)
                              .withOpacity(0.4)),
                    ),
                    child: Row(
                      children: [
                        Icon(
                          err != null ? Icons.sync_problem : Icons.hourglass_bottom,
                          color: err != null ? AppTheme.errorRed : Colors.amber,
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              CustomText.regular(r.candidateName,
                                  fontSize: 15,
                                  color: AppTheme.textLight,
                                  fontWeight: FontWeight.w600),
                              CustomText.mono('ROLE NO: ${r.rollNo}',
                                  fontSize: 12, color: AppTheme.primaryNeon),
                              CustomText.regular(
                                  '${r.verificationStatus} · ${r.createdAt.split(".").first}',
                                  fontSize: 11, color: AppTheme.textMuted),
                              if (err != null && err.isNotEmpty)
                                Padding(
                                  padding: const EdgeInsets.only(top: 3),
                                  child: CustomText.regular(err,
                                      fontSize: 11, color: AppTheme.errorRed),
                                ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
          ],
        );
      }),
    );
  }
}
