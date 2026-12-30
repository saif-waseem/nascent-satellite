import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/upload_bar.dart';
import 'package:pos_app/core/models/sync_queue_item.dart';
import 'package:pos_app/core/providers/sync_status_provider.dart';

void main() {
  test('queue counter scopes old and new writes to the active shop', () {
    SyncQueueItem row(Map<String, dynamic> data, String path) => SyncQueueItem(
      id: 'one',
      data: data,
      action: SyncAction.update,
      collectionPath: path,
      createdAt: DateTime(2026),
    );
    expect(belongsToShop(row({'tenantId': 'a'}, 'catalog/one'), 'b'), false);
    expect(belongsToShop(row({'_queueTenant': 'a'}, 'catalog/one'), 'a'), true);
    expect(belongsToShop(row({}, 'tenants/b'), 'b'), true);
    expect(belongsToShop(row({}, 'catalog/one'), 'b'), false);
  });

  testWidgets(
    'only drained entries advance progress and a new batch starts at zero',
    (tester) async {
      var s = SyncStatus(
        syncState: SyncState.offline,
        isOnline: false,
        pendingWritesCount: 3,
      );
      Future<void> show() async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: SizedBox(
                width: 280,
                child: UploadBar(
                  completed: s.completedWritesCount,
                  pending: s.pendingWritesCount,
                  waiting: true,
                ),
              ),
            ),
          ),
        );
      }

      s = s.withPending(3);
      expect(s.completedWritesCount, 0);
      s = s.withPending(2).withPending(3);
      await show();
      expect(
        tester
            .widget<LinearProgressIndicator>(
              find.byType(LinearProgressIndicator),
            )
            .value,
        .25,
      );
      expect(find.textContaining('متبقٍ 3'), findsOneWidget);
      s = s.withPending(0);
      await show();
      expect(find.byType(LinearProgressIndicator), findsNothing);
      expect(s.withPending(1).completedWritesCount, 0);
    },
  );
}
