# Offline cashier reads (041)

Base 0b22708, fixes. The previous code waited on unbounded REST reads and refreshed the whole tenant during anonymous sign-in. Tier D personnel and roles also needed live reads on every opening.

- po/lib/core/providers/network_provider.dart and sync_status_provider.dart share interface changes and startup detection. firestore_rest_service.dart limits document, list and query reads to four seconds. Writes and license checks retain their own policies.
- Product repository and product providers render existing local rows while refreshing. Background reads still honor pending changes. Category snapshots use per-store preferences. A stock refresh can wait up to three seconds. Online availability cannot be inferred from Wi-Fi alone.
- Staff repository uses device secure storage scoped to the store, device and table on transport failures. No unverified manager creation. An explicit refusal clears that snapshot. Dashboard offers retry. Remote revocations cannot be known while disconnected. Staff and roles must each be read successfully online before offline use. Attendance list deadlines and error states do not invent punches.
- Tested against local fixtures only. 124 passed, 12 skipped in the ordinary run, 13 passed separately for device seats. Regressions in offline_network_test.dart, staff_storage_test.dart and offline_catalog_test.dart cover stalled sockets, missing interface, late catalog, category restart and personnel isolation. No live client or airplane-mode hardware test.
- No schema changes, remote rollout or customer data edits. Revert this batch before packaging to roll back. Preserve application data and the pending queue. Verify refresh on a real D device before broad distribution.
