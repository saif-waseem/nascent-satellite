# CODEX-044 | Cashier printer selection and persistent label fields

Base development ba35fbb. Scope po only. No release or live data change.

- core/utils/windows_print_job.dart resolves the named Windows queue or current OS default for each job. A missing configured queue stops the job. No manual protocol, size override or retry dialog.
- printing_service.dart, barcode_label.dart use the current printable area. Sales and purchases paginate. Mobile Bluetooth paths remain separate.
- DevicesTab and printer_settings_repository.dart persist name, price and printed digits on this installation for individual and batch prints. BarcodePrintingScreen handles quantities. Removed unused template selector from CustomizationTab.
- Flutter test --no-pub with loopback defines on barcode_label_test.dart, bluetooth_printer_test.dart and printer_preferences_test.dart passed 18 tests. Verified 12 rendered labels with ZXing at 203.2 dpi, including 32x16, 40x20 and 50x25 mm. Reviewed simulated 58 mm invoice and tested A4 purchase. Static scan showed style hints.
- Next verify three consecutive labels and receipt on customer hardware. OS virtual queues may show their own file picker. Verify feed, sensor and paper stock in driver. No hardware claim.
- Rollback by reverting this commit. Original app presets remain untouched. New optional field preferences can be ignored.
