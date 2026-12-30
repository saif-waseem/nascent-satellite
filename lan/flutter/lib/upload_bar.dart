import 'package:flutter/material.dart';

/// Counts acknowledged queue entries only. New entries extend the same batch.
class UploadBar extends StatelessWidget {
  final int pending, completed;
  final bool waiting;
  const UploadBar({
    super.key,
    required this.pending,
    required this.completed,
    required this.waiting,
  });

  @override
  Widget build(BuildContext context) {
    if (pending == 0) return const SizedBox.shrink();
    final total = pending + completed;
    final color = waiting
        ? Colors.orange.shade800
        : Theme.of(context).colorScheme.primary;
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Directionality(
        textDirection: TextDirection.rtl,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '${waiting ? "محفوظ محلياً · بانتظار الرفع" : "رفع التغييرات"} · اكتمل $completed من $total · متبقٍ $pending',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 12),
              ),
              const SizedBox(height: 5),
              LinearProgressIndicator(
                value: completed / total,
                color: color,
                semanticsLabel: 'عمليات الرفع المؤكدة',
              ),
            ],
          ),
        ),
      ),
    );
  }
}
