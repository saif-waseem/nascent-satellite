import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_models/shared_models.dart';
import 'package:uuid/uuid.dart';

final cashierStockProvider = Provider((ref) => CashierStockService());

class CashierStockService {
  static const _url = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://axcdhxubqzbzjpbhyvvf.supabase.co',
  );
  static const _publicKey = String.fromEnvironment(
    'SUPABASE_ANON_KEY',
    defaultValue: 'sb_publishable_wVnAoc2K3TewY6Wpb0-D4Q_fX94VBMH',
  );
  static const _vault = FlutterSecureStorage();

  String get url => _url;
  String get publishableKey => _publicKey;
  Future<String?> deviceKey(String tenant) =>
      _vault.read(key: 'stock_key_$tenant');

  Future<bool> linked(String tenant) async =>
      (await SharedPreferences.getInstance()).getBool('stock_linked_$tenant') ??
      false;

  Future<void> pair(String tenant, String key) async {
    if (tenant.isEmpty || tenant == 'local_default')
      throw StateError('اختر متجراً سحابياً');
    await _send(tenant, key, []);
    await _vault.write(key: 'stock_key_$tenant', value: key);
    await (await SharedPreferences.getInstance()).setBool(
      'stock_linked_$tenant',
      true,
    );
  }

  static List<Map<String, dynamic>> movements(
    SalesInvoiceModel invoice,
    ProductModel? Function(String) lookup,
  ) {
    final quantities = <String, int>{};
    for (final line in invoice.items) {
      final product = lookup(line.productId);
      if (product == null ||
          product.tenantId != invoice.tenantId ||
          product.variants.isNotEmpty)
        continue;
      quantities.update(
        line.productId,
        (v) => v + line.quantity,
        ifAbsent: () => line.quantity,
      );
    }
    return [
      for (final e in quantities.entries)
        if (e.value != 0)
          {
            'operation': const Uuid().v5(
              Namespace.url.value,
              jsonEncode([
                invoice.tenantId,
                invoice.id,
                e.key,
                invoice.isReturned,
              ]),
            ),
            'product': e.key,
            'receipt': invoice.receiptNumber,
            if (invoice.addedBy != null) 'staff': invoice.addedBy,
            'delta': invoice.isReturned ? e.value : -e.value,
          },
    ];
  }

  Future<Map<String, int>> balances(String tenant, Iterable<String> ids) async {
    final result = <String, int>{};
    final unique = ids.toSet().toList();
    for (var offset = 0; offset < unique.length; offset += 50) {
      final chunk = unique.skip(offset).take(50).map(jsonEncode).join(',');
      final uri = Uri.parse('$_url/rest/v1/products').replace(
        queryParameters: {
          'tenant_id': 'eq.$tenant',
          'id': 'in.($chunk)',
          'select': 'id,stock_quantity',
        },
      );
      final response = await http
          .get(uri, headers: {'apikey': _publicKey})
          .timeout(const Duration(seconds: 10));
      if (response.statusCode != 200)
        throw StateError('تعذرت قراءة رصيد المخزون');
      for (final row in jsonDecode(response.body) as List) {
        result[row['id'] as String] = row['stock_quantity'] as int;
      }
    }
    return result;
  }

  Future<void> writeProduct(String id, Map<String, dynamic> job) async {
    final tenant = job['tenantId'];
    final action = job['action'];
    final backup = job['backup'];
    if (tenant is! String ||
        tenant.isEmpty ||
        id.isEmpty ||
        job['id'] != id ||
        !const {'create', 'patch', 'delete'}.contains(action) ||
        (action == 'delete'
            ? backup != null
            : backup is! Map ||
                  backup['id'] != id ||
                  backup['tenantId'] != tenant)) {
      throw StateError('تعذرت مطابقة المنتج والمتجر في عملية الحفظ');
    }
    final key = await deviceKey(tenant);
    const timeout = Duration(seconds: 15);
    final headers = {
      'apikey': publishableKey,
      'Content-Type': 'application/json',
    };
    if (key != null && key.isNotEmpty) {
      // A timeout may mean the server committed. Only retry the same operation ID.
      final response = await http
          .post(
            Uri.parse('$url/rest/v1/rpc/write_cashier_catalog'),
            headers: headers,
            body: jsonEncode({
              'p_tenant': tenant,
              'p_device_key': key,
              'p_id': id,
              'p_operation': job['operation'],
              'p_action': action,
              'p_before': job['before'],
              'p_patch': job['patch'],
            }),
          )
          .timeout(timeout);
      if (response.statusCode != 204 && response.statusCode != 200) {
        throw StateError('تعذر تأكيد مزامنة المنتج (${response.statusCode})');
      }
      return;
    }
    if (await linked(tenant)) throw StateError('أعد ربط جهاز الكاشير بالمخزون');

    // Existing unpaired clients. Never upsert across tenants, repeat a full stale
    // snapshot, or acknowledge a patch that did not match a row.
    final endpoint = Uri.parse('$url/rest/v1/products');
    final scope = {'tenant_id': 'eq.$tenant', 'id': 'eq.$id'};
    final uri = endpoint.replace(queryParameters: scope);
    void check(http.Response response) {
      if (response.statusCode < 200 || response.statusCode >= 300) {
        throw StateError('تعذّر تأكيد حفظ المنتج (${response.statusCode})');
      }
    }

    Map<String, dynamic>? single(http.Response response) {
      check(response);
      final rows = jsonDecode(utf8.decode(response.bodyBytes));
      if (rows is List && rows.isEmpty) return null;
      if (rows is! List ||
          rows.length != 1 ||
          rows.single is! Map<String, dynamic> ||
          rows.single['id'] != id ||
          rows.single['tenant_id'] != tenant) {
        throw StateError('تعذّرت مطابقة بيانات المنتج');
      }
      return rows.single as Map<String, dynamic>;
    }

    Future<Map<String, dynamic>?> read() async =>
        single(await http.get(uri, headers: headers).timeout(timeout));
    if (action == 'delete') {
      check(await http.delete(uri, headers: headers).timeout(timeout));
      if (await read() != null) throw StateError('لم يتأكد حذف المنتج');
      return;
    }
    final patch = Map<String, dynamic>.from(job['patch'] as Map);
    final before = Map<String, dynamic>.from(job['before'] as Map);
    final allowed = ProductCatalog.columns.values.toSet()
      ..removeAll(['id', 'tenant_id', 'rating', 'sales_count']);
    if (patch.isEmpty ||
        !allowed.containsAll(patch.keys) ||
        (action == 'patch' && !before.keys.toSet().containsAll(patch.keys))) {
      throw StateError('حقول تعديل المنتج غير مكتملة');
    }
    bool matches(Map<String, dynamic>? row, Map<String, dynamic> expected) {
      if (row == null) return false;
      final normalized = ProductCatalog.encode(ProductCatalog.decode(row));
      return expected.entries.every((entry) {
        if (!row.containsKey(entry.key)) return false;
        if (entry.key == 'expiry_date' &&
            entry.value is String &&
            row[entry.key] is String) {
          final saved = DateTime.tryParse(row[entry.key] as String);
          final input = entry.value as String;
          final sent = DateTime.tryParse(input);
          if (saved == null || sent == null) return false;
          // A timezone-free catalogue date is stored by Postgres as UTC.
          final date = sent.isUtc
              ? sent
              : DateTime.utc(
                  sent.year,
                  sent.month,
                  sent.day,
                  sent.hour,
                  sent.minute,
                  sent.second,
                  sent.millisecond,
                  sent.microsecond,
                );
          return saved.isAtSameMomentAs(date);
        }
        return CatalogUndo.sameValue(row[entry.key], entry.value) ||
            CatalogUndo.sameValue(normalized[entry.key], entry.value);
      });
    }

    void setBackup(Map<String, dynamic> confirmed) {
      final snapshot = Map<String, dynamic>.from(backup as Map);
      final saved = ProductCatalog.decode(confirmed).toJson();
      for (final entry in ProductCatalog.columns.entries) {
        if (confirmed.containsKey(entry.value))
          snapshot[entry.key] = saved[entry.key];
      }
      job['backup'] = snapshot;
    }

    final writeHeaders = {...headers, 'Prefer': 'return=representation'};
    Map<String, dynamic>? saved;
    if (action == 'create') {
      final response = await http
          .post(
            endpoint,
            headers: writeHeaders,
            body: jsonEncode({'id': id, 'tenant_id': tenant, ...patch}),
          )
          .timeout(timeout);
      saved = response.statusCode == 409 ? await read() : single(response);
    } else {
      final current = await read();
      if (matches(current, patch)) {
        setBackup(current!);
        return;
      }
      if (current == null || !matches(current, before)) {
        throw StateError('تغيّر المنتج على جهاز آخر. راجع التعديل المعلّق');
      }
      final stamp = current['updated_at'];
      final filters = {
        ...scope,
        'updated_at': stamp == null ? 'is.null' : 'eq.$stamp',
      };
      for (final field in ['stock_quantity', 'is_archived', 'in_stock']) {
        if (patch.containsKey(field)) {
          filters[field] = current[field] == null
              ? 'is.null'
              : 'eq.${current[field]}';
        }
      }
      saved = single(
        await http
            .patch(
              endpoint.replace(queryParameters: filters),
              headers: writeHeaders,
              body: jsonEncode({
                ...patch,
                'updated_at': DateTime.now().toUtc().toIso8601String(),
              }),
            )
            .timeout(timeout),
      );
    }
    if (!matches(saved, patch))
      throw StateError('لم يتأكد حفظ كل الحقول. بقيت العملية معلّقة');
    // Back up the confirmed row including concurrent changes to untouched fields.
    setBackup(saved!);
  }

  Future<void> submit(String tenant, List<dynamic> movements) async {
    final key = await _vault.read(key: 'stock_key_$tenant');
    if (key == null) throw StateError('أعد ربط جهاز الكاشير بالمخزون');
    await _send(tenant, key, movements);
  }

  Future<void> _send(String tenant, String key, List<dynamic> movements) async {
    final response = await http
        .post(
          Uri.parse('$_url/rest/v1/rpc/submit_cashier_stock'),
          headers: {'apikey': _publicKey, 'Content-Type': 'application/json'},
          body: jsonEncode({
            'p_tenant': tenant,
            'p_device_key': key,
            'p_movements': movements,
          }),
        )
        .timeout(const Duration(seconds: 20));
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw StateError(
        'تعذرت مزامنة المخزون (${response.statusCode}): ${response.body}',
      );
    }
  }
}
