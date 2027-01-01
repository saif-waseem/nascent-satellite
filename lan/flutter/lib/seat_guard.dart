import 'package:gd_health/gd_health.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'device_seat.dart';
import 'transfer.dart';
import 'plan_notice.dart';

class SeatGuard extends StatefulWidget {
  final String tenant, module, tier;
  final Widget child;
  final VoidCallback? refreshPlan;
  final Future<bool> Function(String)? activate;
  final String Function(Object)? activationError;
  final TransferData? transferData;
  const SeatGuard({
    super.key,
    this.refreshPlan,
    this.activate,
    this.activationError,
    this.transferData,
    required this.tenant,
    required this.module,
    required this.tier,
    required this.child,
  });
  @override
  State<SeatGuard> createState() => _SeatGuardState();
}

class _SeatGuardState extends State<SeatGuard> {
  Timer? timer;
  bool checking = false, entry = false, ready = false;
  Map<String, dynamic>? license;
  String? error;
  final input = TextEditingController();
  @override
  void initState() {
    super.initState();
    load();
  }

  Future<void> load() async {
    try {
      license = await DeviceSeat.cached(widget.tenant, widget.module);
      if (!mounted) return;
      if (license == null && widget.module == 'pos' &&
          await DeviceSeat.transferLabel(widget.tenant, widget.module) != null) {
        // The device still has its identity. Ask for its existing enrollment
        // once before requiring a code. No code means no new seat can be taken.
        if (!mounted) return;
        await validate();
        if (!mounted) return;
      } else if (license != null) {
        await validate();
      }
      if (mounted) setState(() => entry = license == null);
    } catch (e) {
      Health.record('license');
      if (mounted) setState(() => error = e.toString());
    }
    if (mounted)
      timer = Timer.periodic(const Duration(minutes: 1), (_) => validate());
  }

  Future<void> validate() async {
    if (checking || entry) return;
    setState(() => checking = true);
    final before = license;
    try {
      await DeviceSeat.check(widget.tenant, widget.module);
      license = await DeviceSeat.cached(widget.tenant, widget.module);
      error = null;
      if (mounted &&
          license?['transfer'] == null &&
          (license?['tier'] != widget.tier ||
              license?['expiry'] != before?['expiry'] ||
              license?['capacity'] != before?['capacity'] ||
              before?['transfer'] != null)) {
        widget.refreshPlan?.call();
      }
    } on SeatDenied catch (e) {
      Health.record('license');
      license = null;
      entry = true;
      error = e.toString();
    } catch (e) {
      Health.record('license');
      error = e.toString();
    } finally {
      checking = false;
      if (mounted) setState(() => ready = true);
    }
  }

  Future<void> _refreshAfterTransfer() async {
    // A background check may still be returning the pre-transfer state.
    if (checking) {
      throw const FormatException(
        'يجري تحديث الترخيص. انتظر لحظة ثم حاول مجدداً.',
      );
    }
    await validate();
    if (!mounted || entry) return;
    if (error != null || license == null) {
      throw const FormatException(
        'تعذّر تحديث الترخيص. تحقّق من الإنترنت ثم أعد المحاولة.',
      );
    }
    if (license?['transfer'] != null) {
      throw const FormatException(
        'لم يصل تحديث الباقة بعد. حاول تحديث الترخيص مجدداً.',
      );
    }
  }

  @override
  void dispose() {
    Health.permitCloud(false);
    timer?.cancel();
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final expiry = DateTime.tryParse(license?['expiry']?.toString() ?? '');
    final pending = license?['transfer'];
    Health.permitCloud(
      widget.tier == 'D' &&
          license?['tier'] == 'D' &&
          license?['allowed'] == true &&
          pending == null &&
          expiry != null &&
          expiry.isAfter(DateTime.now()),
    );
    if (pending is Map<String, dynamic> &&
        widget.transferData != null &&
        (expiry == null || DateTime.now().isBefore(expiry))) {
      return TransferPage(
        key: ValueKey(pending['id']),
        tenant: widget.tenant,
        module: widget.module,
        job: pending,
        onFinished: _refreshAfterTransfer,
        data: widget.transferData!,
      );
    }
    if (license?['allowed'] == true &&
        license?['tier'] == widget.tier &&
        (expiry == null || DateTime.now().isBefore(expiry)))
      return PlanNotice(tenant:widget.tenant,module:widget.module,license:license!,child:widget.child);
    if (!entry && !ready && error == null)
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    return Scaffold(
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(24),
          children: [
            const Text('اعتماد الجهاز في الاشتراك'),
            if (entry && widget.activate != null)
              Text('المتجر المحفوظ: ${widget.tenant}'),
            if (error != null) Text(error!),
            if (!entry && license != null)
              const Text(
                'تغيّر الاشتراك أو انتهت صلاحيته. اتصل بالإنترنت لتحديث الترخيص.',
              ),
            if (entry)
              TextField(
                controller: input,
                textDirection: TextDirection.ltr,
                enabled: !checking,
                decoration: const InputDecoration(
                  labelText: 'رمز تفعيل الاشتراك',
                ),
              ),
            FilledButton(
              onPressed: checking
                  ? null
                  : () async {
                      if (!entry) {
                        await validate();
                        return;
                      }
                      setState(() => checking = true);
                      try {
                        final activate = widget.activate;
                        if (activate != null) {
                          if (!await activate(input.text.trim()) || !mounted)
                            return;
                        } else {
                          await DeviceSeat.reserve(
                            widget.tenant,
                            widget.module,
                            input.text.trim(),
                          );
                        }
                        license = await DeviceSeat.cached(
                          widget.tenant,
                          widget.module,
                        );
                        if (!mounted || license == null) return;
                        entry = false;
                        ready = true;
                        error = null;
                        input.clear();
                        if (mounted) widget.refreshPlan?.call();
                      } catch (e) {
                        Health.record('license');
                        error = widget.activationError?.call(e) ?? e.toString();
                      } finally {
                        if (mounted) setState(() => checking = false);
                      }
                    },
              child: Text(
                checking
                    ? 'جارٍ التحقق…'
                    : entry
                    ? 'اعتماد هذا الجهاز'
                    : 'تحديث الترخيص',
              ),
            ),
          ],
        ),
      ),
    );
  }
}
