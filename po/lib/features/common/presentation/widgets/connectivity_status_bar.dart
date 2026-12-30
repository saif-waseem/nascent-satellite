import 'package:flutter/material.dart';
import 'package:gd_lan/upload_bar.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../../../../core/providers/sync_status_provider.dart';

class ConnectivityStatusBar extends ConsumerWidget {
  const ConnectivityStatusBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(syncStatusProvider);
    if (!status.isCloudAllowed) return const SizedBox.shrink();
    if (!status.isOnline && status.pendingWritesCount == 0) {
      return const Padding(
        padding: EdgeInsets.all(8),
        child: Text('دون اتصال · الحفظ المحلي متاح'),
      );
    }
    return UploadBar(
      pending: status.pendingWritesCount,
      completed: status.completedWritesCount,
      waiting: !status.isOnline || status.syncState == SyncState.error,
    );
  }
}
