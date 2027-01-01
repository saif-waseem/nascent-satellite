# CODEX-045 | Offline cashier activation

Codex, 2027-01-02 local time, codex/offline-activation-045. Based on development 0adfb6d ([previous](CODEX-044.md)). Tested locally. Field confirmation pending.

## Outcome
Keep the last explicitly selected POS shop across loss of the preference, without storing another activation code. The secure pointer needs a matching local shop, device and valid cached seat. Do not enumerate other stores. Manual switch clears the pointer. A new activation or a missing identity and grant still needs online verification.

## Changes
- po/lib/core/services/cashier_selection.dart, tenant_provider.dart and main.dart verify the result of saving the selection, restore it during startup and allow pending secure writes to drain on Windows exit.
- lan/flutter/lib/device_vault.dart serializes operations in this isolate and verifies changed writes. The Windows implementation of the installed secure storage package replaces a shared file. This is a risk, not a confirmed reproduction on a customer machine. gd_lan.dart, plan_notice.dart, cashier_stock_service.dart, media_service.dart and staff_repository.dart share this queue.
- device_seat.dart and seat_guard.dart recheck an already enrolled POS identity without generating another key. A server authorization denial invalidates the grant. Unavailable services do not revoke it. The vault and check implementation is also used by cars. The extra lookup on missing grant is POS only.
- po/test/offline_selection_test.dart exercises a real temporary Hive box and mocked preference/secure stores. Includes days 1/7/30 vs expiry at 45, store switch, missing key, mismatched tenant and concurrent writes. Updated compact_pos_test.dart and staff_switch_test.dart to include device grants. device_seat_recovery_test.dart checks D recovery with an existing key, 503, 500 and explicit revocation.

## Verification and limits
In po run flutter test --no-pub -j 2 --dart-define=SUPABASE_URL=http://127.0.0.1:38976 --dart-define=SUPABASE_ANON_KEY=local-only. 149 passed, 13 skipped. Run test/device_seat_recovery_test.dart separately with the same flags at port 38972. 14 passed including all 13 environment-gated tests. No production calls needed. Static checks found style notices. No customer hardware, actual long outage or OS keychain test. This cannot recover a deleted secure store offline. The queue does not coordinate independent OS processes.

Next confirm the exact screen on the affected installation. Reopen offline after one successful activation, then reconnect to verify the seat. Revert this commit to roll back. Existing preference names and seat records remain compatible. No release, plan changes or server migrations.
