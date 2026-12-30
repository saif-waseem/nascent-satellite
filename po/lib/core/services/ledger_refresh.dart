import 'package:hive_ce_flutter/hive_flutter.dart';
import '../models/sync_queue_item.dart';
import 'local_db_service.dart';

// Hold the initial pending set even if uploads complete while a query is in flight.
class LedgerRefresh<T> {
  final String shop, table;
  final Box<T> box;
  final Set<String> _pending = {};
  final Map<dynamic, T> _before;

  LedgerRefresh(this.shop, this.table, this.box) : _before = box.toMap() {
    capturePending();
  }

  void capturePending() {
    for (final job in LocalDbService.getBox<SyncQueueItem>(
      'sync_queue',
    ).values) {
      final owner = job.data['tenantId'] ?? job.data['_queueTenant'];
      if (owner != null && owner != shop) continue;
      final parts = job.collectionPath.split('/');
      if (parts.length != 2) continue;
      if (parts.first == table) _pending.add(parts.last);
      if (table == 'customers' && parts.first == 'users')
        _pending.add('user_${parts.last}');
    }
  }

  bool accepts(String id, String tenant, String? localOwner) =>
      id.isNotEmpty &&
      tenant == shop &&
      (localOwner == null || localOwner == shop) &&
      !_pending.contains(id) &&
      identical(_before[id], box.get(id));
}
