import '../services/media_service.dart';
import '../services/media_sync_service.dart';
import '../services/cashier_stock_service.dart';
import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import '../services/local_db_service.dart';
import '../services/firestore_rest_service.dart';
import '../models/sync_queue_item.dart';
import '../services/firebase_rest_auth_service.dart';
import 'tenant_provider.dart';
import '../../features/staff/data/attendance_repository.dart';

enum SyncState { synced, syncing, offline, localOnly, error }

class SyncStatus {
  final SyncState syncState;
  final bool isOnline;
  final bool isCloudAllowed;
  final int pendingWritesCount;
  final int completedWritesCount;

  SyncStatus withPending(int count) => copyWith(
    pendingWritesCount: count,
    completedWritesCount: pendingWritesCount == 0 ? 0 :
        completedWritesCount + (pendingWritesCount - count).clamp(0, pendingWritesCount),
  );

  SyncStatus({
    required this.syncState,
    required this.isOnline,
    this.isCloudAllowed = false,
    this.pendingWritesCount = 0,
    this.completedWritesCount = 0,
  });

  SyncStatus copyWith({
    SyncState? syncState,
    bool? isOnline,
    bool? isCloudAllowed,
    int? pendingWritesCount,
    int? completedWritesCount,
  }) {
    return SyncStatus(
      syncState: syncState ?? this.syncState,
      isOnline: isOnline ?? this.isOnline,
      isCloudAllowed: isCloudAllowed ?? this.isCloudAllowed,
      pendingWritesCount: pendingWritesCount ?? this.pendingWritesCount,
      completedWritesCount: completedWritesCount ?? this.completedWritesCount,
    );
  }
}

bool belongsToShop(SyncQueueItem item, String? tenant) {
  if (tenant == null || tenant.isEmpty) return false;
  final owner = item.data['tenantId'] ?? item.data['_queueTenant'];
  return owner == tenant || (owner == null && item.collectionPath == 'tenants/$tenant');
}

class SyncStatusNotifier extends Notifier<SyncStatus> {
  StreamSubscription? _connectivitySub;
  StreamSubscription? _queueSub;
  bool _running = false;
  bool _needsAnotherPass = false;
  Timer? _retry;

  bool get _canCloudSync => ref.read(tenantProvider).value?.isPosCloudAllowed == true;

  @override
  SyncStatus build() {
    ref.onDispose(() {
      _connectivitySub?.cancel();
      _queueSub?.cancel();
      _retry?.cancel();
    });

    final tenant = ref.watch(tenantProvider).value;
    final cloudAllowed = tenant?.isPosCloudAllowed ?? false;
    final canSync = cloudAllowed;

    ref.listen(firestoreRestServiceProvider, (_, service) {
      if (service.authToken != null && _canCloudSync) {
        scheduleMicrotask(syncPending);
      }
    });
    final pending = _init(tenant?.id);
    if (canSync) scheduleMicrotask(() { if (ref.mounted && _canCloudSync) syncPending(); });

    return SyncStatus(
      syncState: !canSync ? SyncState.localOnly : pending == 0 ? SyncState.synced : SyncState.syncing,
      isOnline: true,
      isCloudAllowed: cloudAllowed,
      pendingWritesCount: pending,
    );
  }

  int _count(String? tenant) => LocalDbService.getBox<SyncQueueItem>('sync_queue')
      .values.where((item)=>belongsToShop(item,tenant)).length;

  int _init(String? tenant) {
    final box = LocalDbService.getBox<SyncQueueItem>('sync_queue');

    // Keep tenant counts independent even if a second shop has pending writes.
    final owned = {for (final item in box.values) if (belongsToShop(item, tenant)) item.key};
    _queueSub = box.watch().listen((event) {
      if (!ref.mounted) return;
      final belongs = !event.deleted && belongsToShop(event.value as SyncQueueItem, tenant);
      if (belongs ? !owned.add(event.key) : !owned.remove(event.key)) return;
      state = state.withPending(owned.length);
      if (!_running && belongs && state.isOnline && _canCloudSync) {
        unawaited(syncPending());
      } else if (belongs && _running) {
        _needsAnotherPass = true;
      }
      _updateSyncState();
    });

    // Connectivity
    _connectivitySub = Connectivity().onConnectivityChanged.listen((results) {
      if (!ref.mounted) return;
      final isOnline = results.any((r) => r != ConnectivityResult.none);
      state = state.copyWith(isOnline: isOnline);
      if (isOnline && _canCloudSync) {
        syncPending();
      }
      _updateSyncState();
    }, onError: (_) {
      // A missing connectivity signal must not disable scheduled retries.
      if (ref.mounted) state = state.copyWith(isOnline: true);
    });
    return owned.length;
  }

  void _updateSyncState() {
    final tenant = ref.read(tenantProvider).value;
    final cloudAllowed = tenant?.isPosCloudAllowed ?? false;
    if (!_canCloudSync) {
      state = state.copyWith(
        syncState: SyncState.localOnly,
        isCloudAllowed: cloudAllowed,
      );
      return;
    }
    if (!state.isOnline) {
      state = state.copyWith(syncState: SyncState.offline, isCloudAllowed: true);
    } else if (state.pendingWritesCount > 0) {
      state = state.copyWith(syncState: SyncState.syncing, isCloudAllowed: true);
    } else {
      state = state.copyWith(syncState: SyncState.synced, isCloudAllowed: true);
    }
  }

  Future<void> syncPending() async {
    if (!ref.mounted) return;
    if (!_canCloudSync) {
      _updateSyncState();
      return;
    }
    if (!state.isOnline || state.pendingWritesCount == 0) return;
    if (_running) {
      _needsAnotherPass = true;
      return;
    }

    _running = true;
    try {
      do {
        _needsAnotherPass = false;
        state = state.copyWith(syncState: SyncState.syncing);
        final box = LocalDbService.getBox<SyncQueueItem>('sync_queue');
        if (box.isEmpty) break;

        final tenantId=ref.read(tenantProvider).value?.id;
        if(tenantId==null || !_canCloudSync)return;
        final owned = box.values.where((item)=>belongsToShop(item,tenantId)).toList()
          ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

        // The protected clock endpoint is independent of the invoice backup.
        final items=owned.where((i)=>!i.collectionPath.startsWith('attendance/')).toList();
        if(items.length!=owned.length){
          try{
            await ref.read(attendanceRepositoryProvider).recover(tenantId,ref.read(sharedPreferencesProvider));
          }catch(_){
            if(!ref.mounted)return;
            state=state.copyWith(syncState:SyncState.error);
          }
          if(!ref.mounted || !_canCloudSync || ref.read(tenantProvider).value?.id!=tenantId || items.isEmpty)return;
        }
        final waitingPhotos = <String>{};
        final deferred = <SyncQueueItem>{};
        final media = MediaSync(ref.read(mediaServiceProvider));
        for(final item in items) {
          if(!_canCloudSync || ref.read(tenantProvider).value?.id!=tenantId)return;
          if(item.data['_primaryDone']==true)continue;
          final isCatalog=item.collectionPath.startsWith('catalog/');
          final movements=item.data['_stockMovements'];
          if(!isCatalog && !(movements is List && item.collectionPath.startsWith('sales_invoices/')))continue;
          try{
            final service=ref.read(cashierStockProvider);
            if(isCatalog){
              if (waitingPhotos.contains(item.id)) {
                deferred.add(item);
                continue;
              }
              try {
                await media.prepare(item,tenantId);
              } catch (_) {
                // Only this product waits. Other items must still reach Supabase.
                waitingPhotos.add(item.id);
                deferred.add(item);
                continue;
              }
              if(!ref.mounted || !_canCloudSync || ref.read(tenantProvider).value?.id!=tenantId)return;
              await service.writeProduct(item.id,item.data);
            }
            else{await service.submit(item.data['tenantId'] as String,movements as List);}
            item.data['_primaryDone']=true;
            await item.save();
          }catch(e){
            debugPrint('Supabase sync warning for ${item.collectionPath}: $e');
            state = state.copyWith(syncState: SyncState.error);
            return; // Retry this operation before sending dependent edits to backup.
          }
        }
        if (!await ref.read(authRestServiceProvider.notifier).ensureSession()) {
          if(ref.mounted) state = state.copyWith(syncState: SyncState.error);
          return;
        }
        if (!ref.mounted || ref.read(tenantProvider).value?.id != tenantId) return;
        final backupService=ref.read(firestoreRestServiceProvider);
        for (final item in items) {
          if(!_canCloudSync || ref.read(tenantProvider).value?.id!=tenantId)return;
          try {
            if (deferred.contains(item) ||
                (item.collectionPath.startsWith('products/') && waitingPhotos.contains(item.id))) continue;
            if(item.collectionPath.startsWith('products/') && item.data['images'] is List){
              await media.prepare(item,tenantId);
              if(!ref.mounted || !_canCloudSync || ref.read(tenantProvider).value?.id!=tenantId)return;
            }
            if(item.collectionPath.startsWith('catalog/')){
              final snapshot=item.data['backup'];
              if(snapshot==null){await backupService.deleteDocument('products/${item.id}');}
              else{await backupService.setDocument('products/${item.id}',Map<String,dynamic>.from(snapshot as Map),isUpdate:true);}
              await box.delete(item.key);continue;
            }
            if (item.action == SyncAction.create ||
                item.action == SyncAction.update) {
              final data = Map<String, dynamic>.from(item.data);
              final movements = data.remove('_stockMovements');
              data.remove('_primaryDone');
              data.remove('_queueTenant');
              await backupService.setDocument(
                item.collectionPath,
                data,
                isUpdate:
                    movements != null || item.action == SyncAction.update ||
                    item.collectionPath.startsWith('products/'),
              );
            } else if (item.action == SyncAction.delete) {
              await backupService.deleteDocument(item.collectionPath);
            }
            await box.delete(item.key);
          } catch (e) {
            debugPrint('Sync failed for item ${item.id}: $e');
            state = state.copyWith(syncState: SyncState.error);
            return; // Stop sync on first error to preserve order
          }
        }
        if (deferred.isNotEmpty && !_needsAnotherPass) {
          if (ref.mounted) state=state.copyWith(syncState:SyncState.error);
          return;
        }
      } while (_needsAnotherPass && state.isOnline);

      if (ref.mounted) _updateSyncState();
    } catch (_) {
      if (ref.mounted) state = state.copyWith(syncState: SyncState.error);
    } finally {
      _running = false;
      _retry?.cancel();
      if (ref.mounted &&
          _canCloudSync &&
          _count(ref.read(tenantProvider).value?.id) > 0) {
        _retry = Timer(const Duration(seconds: 15), syncPending);
      }
    }
  }
}

final syncStatusProvider = NotifierProvider<SyncStatusNotifier, SyncStatus>(
  SyncStatusNotifier.new,
);
