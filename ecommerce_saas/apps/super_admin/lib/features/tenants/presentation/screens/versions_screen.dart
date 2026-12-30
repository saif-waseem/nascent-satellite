import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:gd_health/device_versions.dart';
import 'package:intl/intl.dart' show DateFormat;

const modules = {
  'pos': 'الكاشير',
  'cars': 'عقود السيارات',
  'admin': 'أدمن المتجر',
};

enum VersionState {
  ahead('التصحيح أحدث من رقم المقارنة', Icons.info_outline),
  missing('لا يوجد تقرير', Icons.help_outline),
  unknown('التصحيح غير معروف', Icons.manage_search),
  restart('تم التنزيل • بانتظار إعادة التشغيل', Icons.restart_alt),
  behind('لم يُشغّل التصحيح المطلوب', Icons.update),
  active('التصحيح يعمل', Icons.verified_outlined),
  base('الإصدار الأساسي يعمل', Icons.check_circle_outline);

  final String title;
  final IconData icon;
  const VersionState(this.title, this.icon);
}

VersionState versionState(VersionJson row) {
  if (row['seen_at'] == null) return VersionState.missing;
  final patch = row['current_patch'] as int?,
      next = row['next_patch'] as int?,
      target = row['target'] as int?;
  if (patch == null) return VersionState.unknown;
  if (next != null && next > patch && (target == null || next >= target)) {
    return VersionState.restart;
  }
  if (target == null) return VersionState.unknown;
  if (patch > target) return VersionState.ahead;
  if (patch < target) return VersionState.behind;
  return patch == 0 ? VersionState.base : VersionState.active;
}

Future<VersionJson> ownerVersions(VersionJson body) async {
  final token = await FirebaseAuth.instance.currentUser?.getIdToken();
  if (token == null || token.isEmpty) throw StateError('owner');
  return VersionService.request(body, token: token);
}

class VersionsScreen extends StatefulWidget {
  final Map<String, String> shops;
  final Future<VersionJson> Function(VersionJson) request;
  const VersionsScreen({
    super.key,
    required this.shops,
    this.request = ownerVersions,
  });
  @override
  State<VersionsScreen> createState() => _VersionsScreenState();
}

class _VersionsScreenState extends State<VersionsScreen> {
  final search = TextEditingController();
  String module = '';
  bool loading = true, failed = false, attention = false;
  List<VersionJson> devices = [], targets = [];
  @override
  void initState() {
    super.initState();
    refresh();
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> refresh() async {
    setState(() {
      loading = true;
      failed = false;
    });
    try {
      final rows = <VersionJson>[];
      while (mounted) {
        final page = await widget.request({
          'action': 'list',
          'offset': rows.length,
        });
        if (!mounted) return;
        if (rows.isEmpty) {
          targets = (page['targets'] as List).cast<VersionJson>().toList();
        }
        final batch = (page['devices'] as List).cast<VersionJson>();
        rows.addAll(batch);
        if (batch.length < 200) break;
      }
      for (final row in rows) {
        if (row['target'] != null || row['build'] == null) continue;
        if (!targets.any(
          (t) =>
              t['build'] == row['build'] &&
              t['module'] == row['module'] &&
              t['platform'] == row['platform'],
        )) {
          targets.add({
            for (final field in ['module', 'platform', 'version', 'build'])
              field: row[field],
            'patch': 0,
          });
        }
      }
      final seen = rows.map((r) => r['tenant']).toSet();
      for (final id in widget.shops.keys.where((id) => !seen.contains(id))) {
        rows.add({'tenant': id});
      }
      devices = rows;
    } catch (_) {
      failed = true;
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  Future<void> editTarget() async {
    VersionJson? target = targets.firstOrNull;
    if (target == null) return;
    var input = target['patch'].toString();
    final change = await showDialog<VersionJson>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StatefulBuilder(
          builder: (ctx, update) {
            final patch = int.tryParse(input.trim());
            return AlertDialog(
              title: const Text('التصحيح المنشور على stable'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'طابق الرقم مع Shorebird لكل إصدار ومنصة. هذا يغيّر المقارنة فقط ولا ينشر تحديثاً.',
                    ),
                    DropdownButton<VersionJson>(
                      value: target,
                      isExpanded: true,
                      items: [
                        for (final t in targets)
                          DropdownMenuItem(
                            value: t,
                            child: Text(
                              '${modules[t['module']]} • ${t['platform']} • ${t['version']}+${t['build']}',
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                      ],
                      onChanged: (t) {
                        if (t != null) {
                          update(() {
                            target = t;
                            input = t['patch'].toString();
                          });
                        }
                      },
                    ),
                    TextFormField(
                      key: ObjectKey(target),
                      initialValue: input,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                        labelText: 'رقم التصحيح • 0 للأساس',
                      ),
                      onChanged: (value) => update(() {
                        input = value;
                      }),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('رجوع'),
                ),
                FilledButton(
                  onPressed: patch == null || patch < 0 || patch > 2147483647
                      ? null
                      : () => Navigator.pop(ctx, {
                          ...target!,
                          'patch': patch,
                          'action': 'target',
                        }),
                  child: const Text('حفظ المقارنة'),
                ),
              ],
            );
          },
        ),
      ),
    );
    if (change == null || !mounted) return;
    setState(() => loading = true);
    try {
      final reply = await widget.request(change);
      if (reply['allowed'] != true) throw StateError('rejected');
      if (mounted) await refresh();
    } catch (_) {
      if (mounted) {
        setState(() => loading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'تعذر حفظ المقارنة. حدّث القائمة قبل إعادة المحاولة.',
            ),
          ),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final term = search.text.trim().toLowerCase();
    final visible = devices.where((r) {
      if (module.isNotEmpty && r['module'] != module) return false;
      if (attention &&
          [VersionState.active, VersionState.base].contains(versionState(r))) {
        return false;
      }
      return '${widget.shops[r['tenant']] ?? ''} ${r['tenant']} ${r['label'] ?? ''} ${r['platform'] ?? ''}'
          .toLowerCase()
          .contains(term);
    }).toList();
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('تحديثات الأجهزة'),
          actions: [
            IconButton(
              tooltip: 'التصحيح المنشور',
              icon: const Icon(Icons.tune),
              onPressed: loading || failed || targets.isEmpty
                  ? null
                  : editTarget,
            ),
            IconButton(
              tooltip: 'تحديث التقارير',
              icon: const Icon(Icons.refresh),
              onPressed: loading ? null : refresh,
            ),
          ],
        ),
        body: SafeArea(
          child: Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 900),
              child: loading
                  ? const LinearProgressIndicator()
                  : failed
                  ? Center(
                      child: TextButton.icon(
                        onPressed: refresh,
                        icon: const Icon(Icons.refresh),
                        label: const Text(
                          'تعذر جلب التقارير. تحقق من اتصال المالك والخدمة وأعد المحاولة.',
                        ),
                      ),
                    )
                  : ListView.builder(
                      padding: const EdgeInsets.all(14),
                      itemCount: visible.length + 1,
                      itemBuilder: (context, i) {
                        if (i == 0) {
                          return Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TextField(
                                controller: search,
                                onChanged: (_) => setState(() {}),
                                decoration: const InputDecoration(
                                  prefixIcon: Icon(Icons.search),
                                  hintText: 'متجر، معرّف أو رمز جهاز',
                                  border: OutlineInputBorder(),
                                ),
                              ),
                              const SizedBox(height: 8),
                              Wrap(
                                spacing: 6,
                                children: [
                                  for (final entry in {
                                    '': 'الكل',
                                    ...modules,
                                  }.entries)
                                    ChoiceChip(
                                      selected: module == entry.key,
                                      label: Text(entry.value),
                                      onSelected: (_) =>
                                          setState(() => module = entry.key),
                                    ),
                                  FilterChip(
                                    selected: attention,
                                    label: const Text('بحاجة للمتابعة'),
                                    onSelected: (v) =>
                                        setState(() => attention = v),
                                  ),
                                ],
                              ),
                              const Text(
                                'بحسب آخر تقرير لكل جهاز. غياب التقرير لا يعني فشل التحديث.',
                              ),
                              if (visible.isEmpty)
                                const Padding(
                                  padding: EdgeInsets.all(24),
                                  child: Text('لا توجد نتائج مطابقة'),
                                ),
                            ],
                          );
                        }
                        final row = visible[i - 1];
                        return DeviceVersionCard(
                          row: row,
                          shop: widget.shops[row['tenant']] ?? row['tenant'],
                        );
                      },
                    ),
            ),
          ),
        ),
      ),
    );
  }
}

class DeviceVersionCard extends StatelessWidget {
  final VersionJson row;
  final String shop;
  const DeviceVersionCard({super.key, required this.row, required this.shop});
  @override
  Widget build(BuildContext context) {
    final state = versionState(row);
    final theme = Theme.of(context);
    final date = DateTime.tryParse(row['seen_at']?.toString() ?? '')?.toLocal();
    final color = switch (state) {
      VersionState.active || VersionState.base =>
        theme.brightness == Brightness.dark
            ? Colors.greenAccent
            : Colors.green.shade800,
      VersionState.behind => theme.colorScheme.error,
      _ => theme.colorScheme.primary,
    };
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(shop, style: theme.textTheme.titleMedium),
            Text(
              [
                row['tenant'],
                modules[row['module']],
                row['platform'],
                row['label'],
              ].whereType<String>().join(' • '),
            ),
            const Divider(),
            Row(
              children: [
                Icon(state.icon, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    state.title,
                    style: TextStyle(color: color, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            if (row['build'] != null) ...[
              Text('الإصدار  \u2066${row['version']}+${row['build']}\u2069'),
              Text(
                'التصحيح الجاري  ${row['current_patch'] ?? 'غير معروف'}  •  المطلوب  ${row['target'] ?? 'غير مسجّل'}',
              ),
              if (row['next_patch'] != null &&
                  row['next_patch'] != row['current_patch'])
                Text('عند التشغيل التالي  ${row['next_patch']}'),
            ],
            if (date != null)
              Text(
                'آخر تقرير  \u2066${DateFormat('yyyy/MM/dd  HH:mm').format(date)}\u2069',
              ),
            if (row['module'] == null)
              const Text('لا توجد أجهزة مسجلة أو تقارير مرتبطة بهذا المتجر.'),
          ],
        ),
      ),
    );
  }
}
