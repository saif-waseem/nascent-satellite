# Optional cashier shifts (043)

Development ca7b8cc. POS only. The manager switch in customization_tab.dart and shift_requirement_tile.dart saves a per-store preference on this register. New default is direct selling after staff login. Mandatory opening and the staff-switch guard apply only when enabled. The dashboard still exposes closing an existing local shift. Attendance, permissions and report history are unchanged.

shift_repository.dart and shift_management_dialog.dart handle cached shifts by tenant and employee and preserve matching legacy entries until closed. sales_management_screen.dart and compact_sale.dart accept an absent shift in both layouts without a dummy financial record.

Results in po: 143 passed with 12 skipped, 13 device-seat cases passed separately. compact_pos_test.dart checks manager changes, shop isolation, access, prior open shift and disabled/enabled checkout. No production business data modified. No physical customer device test. Turn the setting on to restore mandatory shifts. For rollout rollback use the matching platform and release patch number in Shorebird. Publishing and on-device installation must be verified separately.
