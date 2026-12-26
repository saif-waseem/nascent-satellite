import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

class BarcodeScannerDialog extends StatefulWidget {
  const BarcodeScannerDialog({super.key});
  @override
  State<BarcodeScannerDialog> createState() => _BarcodeScannerDialogState();
}

class _BarcodeScannerDialogState extends State<BarcodeScannerDialog> {
  final input = TextEditingController();
  bool completed = false;
  bool camera = false;
  void accept(String? value) {
    if (!mounted || completed || value == null || value.trim().isEmpty) return;
    completed = true;
    Navigator.pop(context, value.trim());
  }

  @override
  void dispose() {
    input.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final supportsCamera = kIsWeb || [TargetPlatform.android, TargetPlatform.iOS, TargetPlatform.macOS].contains(defaultTargetPlatform);
    return AlertDialog(
      title: const Text('قراءة الباركود'),
      scrollable: true,
      content: SizedBox(width: 390, child: Column(mainAxisSize: MainAxisSize.min, children: [
        if (camera)
          SizedBox(height: 220, child: MobileScanner(onDetect: (capture) {
            accept(capture.barcodes.firstOrNull?.rawValue);
          })),
        TextField(controller: input, autofocus: true, textDirection: TextDirection.ltr,
          decoration: const InputDecoration(labelText: 'قارئ USB أو Bluetooth أو إدخال يدوي'),
          onSubmitted: accept),
        if (supportsCamera) TextButton.icon(onPressed: ()=>setState(()=>camera=!camera),
          icon: const Icon(Icons.camera_alt), label: Text(camera?'إغلاق الكاميرا':'فتح الكاميرا')),
      ])),
      actions: [
        TextButton(onPressed: ()=>Navigator.pop(context), child: const Text('إلغاء')),
        FilledButton(onPressed: ()=>accept(input.text), child: const Text('تأكيد')),
      ],
    );
  }
}