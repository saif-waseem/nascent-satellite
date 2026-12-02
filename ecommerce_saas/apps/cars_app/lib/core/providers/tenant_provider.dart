import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_models/shared_models.dart';
import '../services/local_db_service.dart';
import '../services/cars_supabase_service.dart';

final sharedPreferencesProvider = Provider<SharedPreferences>((ref) {
  throw UnimplementedError('Initialize sharedPreferencesProvider in main.dart');
});

class TenantIdNotifier extends Notifier<String> {
  @override
  String build() {
    final prefs = ref.watch(sharedPreferencesProvider);
    final id = prefs.getString('tenant_id') ?? '';
    return prefs.getBool('cars_license_verified') == true ? id : '';
  }

  Future<void> setTenantId(String id) async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.setString('tenant_id', id);
    await prefs.setBool('cars_license_verified', true);
    state = id;
  }

  Future<void> clearTenantId() async {
    final prefs = ref.read(sharedPreferencesProvider);
    await prefs.remove('tenant_id');
    await prefs.remove('cars_license_verified');
    state = '';
  }
}

final tenantIdProvider = NotifierProvider<TenantIdNotifier, String>(TenantIdNotifier.new);

final tenantProvider = StreamProvider<TenantModel?>((ref) async* {
  final id=ref.watch(tenantIdProvider);
  if(id.isEmpty) {yield null;return;}
  final box=LocalDbService.getBox<TenantModel>('tenants');
  var current=box.get(id);
  if(current!=null) yield current;
  while(ref.mounted) {
    try {
      final doc=await FirebaseFirestore.instance.collection('tenants').doc(id)
          .get(const GetOptions(source:Source.server)).timeout(const Duration(seconds:8));
      if(doc.exists) {
        final data=doc.data()!.map((k,v)=>MapEntry(k,v is Timestamp?v.toDate():v));
        current=TenantModel.fromJson({...data,'id':id});
      } else {
        current=await CarsSupabaseService().getTenant(id);
      }
      if(!ref.mounted) return;
      if(current==null) {await box.delete(id);} else {await box.put(id,current);}
    } catch(_) {
      current ??= await CarsSupabaseService().getTenant(id);
    }
    if(!ref.mounted) return;
    yield current;
    final remaining=current?.carsExpiryDate?.difference(DateTime.now());
    await Future<void>.delayed(remaining!=null && remaining>Duration.zero && remaining<const Duration(minutes:1)
        ? remaining:const Duration(minutes:1));
    if(ref.mounted && current!=null && !current.hasActiveCarsSubscription) yield current;
  }
});
