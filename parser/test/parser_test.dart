import 'package:test/test.dart';
import 'package:kanakku_parser/kanakku_parser.dart';
import 'package:kanakku_parser/categorize.dart';

void main() {
  group('bank SMS formats', () {
    test('Yes Bank debit with balance', () {
      final t = KanakkuParser.parse(
        'Rs.250.00 has been debited from your A/c XX1234 on 12-10-2026. '
        'Avl Bal: Rs.5,432.10. If not done by you, call 18001200.',
        sender: 'VM-YESBNK',
      );
      expect(t, isNotNull);
      expect(t!.amount, 250.00);
      expect(t.direction, TxnDirection.debit);
      expect(t.accountLast4, '1234');
      expect(t.balanceAfter, 5432.10);
      expect(t.bankHint, 'Yes Bank');
    });

    test('SBI UPI debit with VPA name', () {
      final t = KanakkuParser.parse(
        'Dear UPI user, A/c X5678 debited by Rs 499.00 on 12Oct26. '
        'Trf to VPA swiggy@okhdfc (SWIGGY). Ref No 512345678901.',
        sender: 'AD-SBIBNK',
      );
      expect(t, isNotNull);
      expect(t!.amount, 499.00);
      expect(t.direction, TxnDirection.debit);
      expect(t.accountLast4, '5678');
      expect(t.upiRef, '512345678901');
      expect(categorize(t.counterparty)?.category, 'Food Delivery');
    });

    test('HDFC debit at merchant', () {
      final t = KanakkuParser.parse(
        'Rs.1,200.00 debited from A/c **4321 on 12-10-26 at AMAZON INDIA. '
        'Avl bal Rs.23,450.00.',
        sender: 'VM-HDFCBK',
      );
      expect(t, isNotNull);
      expect(t!.amount, 1200.00);
      expect(t.counterparty, contains('AMAZON'));
      expect(categorize(t.counterparty)?.bucket, Bucket.wants);
    });

    test('ICICI Info-format UPI debit', () {
      final t = KanakkuParser.parse(
        'Dear Customer, your A/c XX9012 has been debited with INR 350.00 '
        'on 12-Oct-26. Info: UPI/UBER INDIA/123456. Avl Bal: INR 8,210.55.',
        sender: 'VM-ICICIB',
      );
      expect(t, isNotNull);
      expect(t!.amount, 350.00);
      expect(t.accountLast4, '9012');
      expect(t.counterparty, contains('UBER'));
    });

    test('Salary credit', () {
      final t = KanakkuParser.parse(
        'Rs.45,000.00 credited to your A/c XX1234 on 01-10-2026 by NEFT '
        'SALARY OCT. Avl Bal: Rs.52,300.00.',
        sender: 'VM-YESBNK',
      );
      expect(t, isNotNull);
      expect(t!.direction, TxnDirection.credit);
      expect(t.amount, 45000.00);
    });

    test('Card spend', () {
      final t = KanakkuParser.parse(
        'INR 2,499.00 spent on your Kotak Card 9876 at FLIPKART on 11-10-2026.',
        sender: 'VM-KOTAKB',
      );
      expect(t, isNotNull);
      expect(t!.direction, TxnDirection.debit);
      expect(t.accountLast4, '9876');
      expect(t.bankHint, 'Kotak');
    });
  });

  group('rejections', () {
    test('OTP is never a transaction', () {
      final t = KanakkuParser.parse(
        'Your OTP is 483920 for a transaction of Rs.1,000.00. Do not share it.',
        sender: 'VM-YESBNK',
      );
      expect(t, isNull);
    });

    test('OTP code with full transaction shape is still rejected', () {
      // v1.3: the code value is what makes this an OTP message —
      // amount + verb + account must not rescue it.
      final t = KanakkuParser.parse(
        'OTP is 654321. Rs.500.00 will be debited from A/c XX1234 '
        'on approval. Valid for 10 mins.',
        sender: 'VM-YESBNK',
      );
      expect(t, isNull);
    });

    test('OTP words without amount/account shape are rejected', () {
      final t = KanakkuParser.parse(
        'Do not share your OTP with anyone. Bank never asks for it. '
        'Rs.750.00 was debited.',
        sender: 'VM-YESBNK',
      );
      expect(t, isNull);
    });

    test('Promo is rejected', () {
      final t = KanakkuParser.parse(
        'Congratulations! You have won a pre-approved loan of Rs.5,00,000. Apply now!',
        sender: 'VM-ADPROM',
      );
      expect(t, isNull);
    });

    test('Plain alert without amount is rejected', () {
      final t = KanakkuParser.parse(
        'Your A/c XX1234 statement is ready. Login to view.',
        sender: 'VM-YESBNK',
      );
      expect(t, isNull);
    });
  });

  group('fraud-warning lines (v1.3)', () {
    test('debit alert carrying a do-not-share-OTP warning parses', () {
      final t = KanakkuParser.parse(
        'Rs.250.00 has been debited from your A/c XX1234 on 12-10-2026. '
        'Avl Bal: Rs.5,432.10. Do not share your OTP with anyone. '
        'Bank never calls to ask for it.',
        sender: 'VM-YESBNK',
      );
      expect(t, isNotNull);
      expect(t!.amount, 250.00);
      expect(t.direction, TxnDirection.debit);
      expect(t.accountLast4, '1234');
    });

    test('credit alert carrying a never-share warning parses', () {
      final t = KanakkuParser.parse(
        'INR 1,000.00 credited to your A/c XX9012 on 12-Oct-26. '
        'Never share your account details or OTP with anyone.',
        sender: 'VM-ICICIB',
      );
      expect(t, isNotNull);
      expect(t!.direction, TxnDirection.credit);
    });
  });

  group('dedupe', () {
    test('same txn from SMS and notification shares a key', () {
      const body =
          'Rs.499.00 debited from A/c XX5678. UPI Ref No 512345678901.';
      final a = KanakkuParser.parse(body, source: TxnSource.sms);
      final b = KanakkuParser.parse(body, source: TxnSource.notification);
      expect(a!.dedupeKey, b!.dedupeKey);
    });

    test('same txn arriving twice in one day shares a key', () {
      const body = 'Rs.100.00 debited from A/c XX5678 at STORE.';
      final a = KanakkuParser.parse(
        body,
        source: TxnSource.sms,
        receivedAt: DateTime(2026, 10, 12, 9, 15),
      );
      final b = KanakkuParser.parse(
        body,
        source: TxnSource.email,
        receivedAt: DateTime(2026, 10, 12, 21, 40),
      );
      expect(a!.dedupeKey, b!.dedupeKey);
    });

    test('v1.3: a debit and an equal credit do not collapse', () {
      final debit = KanakkuParser.parse(
        'Rs.100.00 debited from A/c XX5678 at STORE.',
        receivedAt: DateTime(2026, 10, 12, 9, 15),
      );
      final credit = KanakkuParser.parse(
        'Rs.100.00 credited to A/c XX5678 as refund.',
        receivedAt: DateTime(2026, 10, 12, 10, 15),
      );
      expect(debit!.dedupeKey, isNot(credit!.dedupeKey));
    });

    test('v1.3: same-amount debits on different days do not collapse', () {
      const body = 'Rs.100.00 debited from A/c XX5678 at STORE.';
      final a = KanakkuParser.parse(
        body,
        receivedAt: DateTime(2026, 10, 12, 9, 15),
      );
      final b = KanakkuParser.parse(
        body,
        receivedAt: DateTime(2026, 10, 13, 9, 15),
      );
      expect(a!.dedupeKey, isNot(b!.dedupeKey));
    });

    test('identityKey keeps the original formula (entry-id stability)', () {
      final t = KanakkuParser.parse(
        'Rs.499.00 debited from A/c XX5678. UPI Ref No 512345678901.',
        receivedAt: DateTime(2026, 10, 12, 9, 15),
      );
      expect(t!.identityKey, '499.00|5678|512345678901');
      final nextDay = KanakkuParser.parse(
        'Rs.499.00 debited from A/c XX5678. UPI Ref No 512345678901.',
        receivedAt: DateTime(2026, 10, 13, 9, 15),
      );
      expect(nextDay!.identityKey, t.identityKey);
    });
  });
}
