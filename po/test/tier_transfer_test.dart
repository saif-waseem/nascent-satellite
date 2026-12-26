import 'package:flutter_test/flutter_test.dart';
import 'package:gd_lan/transfer.dart';

void main() {
  test(
    'tier verification ignores ordering but detects changed balances and missing rows',
    () {
      final items = [
        {
          'id': 'a',
          'body': {'amount': 20.0},
        },
        {'id': 'b', 'balance': 4},
      ];
      expect(
        fingerprint(items),
        fingerprint([
          items.last,
          {
            'body': {'amount': 20},
            'id': 'a',
          },
        ]),
      );
      expect(fingerprint(items), isNot(fingerprint([items.first])));
      expect(
        fingerprint(items),
        isNot(
          fingerprint([
            items.first,
            {'id': 'b', 'balance': 5},
          ]),
        ),
      );
    },
  );
}
