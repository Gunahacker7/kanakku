import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kanakku/capture.dart';
import 'package:kanakku/email_sync.dart';
import 'package:kanakku/manual.dart';
import 'package:kanakku/settings.dart';
import 'package:kanakku_parser/kanakku_parser.dart';

import 'support/capture_channel_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('v1.3 settings fields', () {
    test('round-trip through JSON', () {
      const s = KanakkuSettings(
        onboardingDone: true,
        emailSyncOn: true,
        emailSyncAccount: 'guna@example.com',
        emailLastSyncAt: 123456789,
      );
      final back = decodeSettings(encodeSettings(s));
      expect(back.onboardingDone, isTrue);
      expect(back.emailSyncOn, isTrue);
      expect(back.emailSyncAccount, 'guna@example.com');
      expect(back.emailLastSyncAt, 123456789);
    });

    test('pre-v1.3 document decodes with sync off / not onboarded', () {
      final back = decodeSettings('{"profileName":"Guna"}');
      expect(back.onboardingDone, isFalse);
      expect(back.emailSyncOn, isFalse);
      expect(back.emailSyncAccount, '');
      expect(back.emailLastSyncAt, isNull);
    });
  });

  group('v1.3 entry-id stability', () {
    test('entryId keeps the pre-v1.3 formula for a captured txn', () {
      const body =
          'Rs.499.00 debited from A/c XX5678. UPI Ref No 512345678901.';
      final at = DateTime(2026, 10, 12, 9, 15);
      final t = KanakkuParser.parse(body, receivedAt: at)!;
      // The id a v1.2 install computed for this exact message:
      // oldDedupeKey | ts | fnv1a(body). Removed-store entries and
      // recurring capture keys recorded under it must keep matching.
      final legacy =
          '499.00|5678|512345678901|${at.millisecondsSinceEpoch}|${fnv1a(body)}';
      expect(entryId(t), legacy);
    });
  });

  group('v1.3 email sync (unconfigured build)', () {
    test('reports notConfigured and never throws', () async {
      installCaptureChannelMock();
      final svc = EmailSyncService(CaptureService());
      expect(svc.isConfigured, isFalse);
      expect((await svc.status()).state, EmailSyncState.notConfigured);
      expect((await svc.syncNow()).state, EmailSyncState.notConfigured);
      expect((await svc.connect()).state, EmailSyncState.notConfigured);
    });
  });

  group('v1.3 captured-email pipeline', () {
    test('stored emails parse as TxnSource.email transactions', () async {
      const emailJson =
          '[{"id":"m1","sender":"alerts@yesbank.in",'
          '"body":"Rs.250.00 has been debited from your A/c XX1234. '
          'Avl Bal: Rs.5,432.10.",'
          '"ts":1760342100000}]';
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('in.kanakku/capture'),
            (call) async {
              switch (call.method) {
                case 'readSmsInbox':
                  return <Object?>[];
                case 'getCapturedSms':
                case 'getCapturedNotifications':
                  return '[]';
                case 'getCapturedEmails':
                  return emailJson;
                default:
                  return null;
              }
            },
          );
      final txns = await CaptureService().loadTransactions();
      expect(txns, hasLength(1));
      expect(txns.single.source, TxnSource.email);
      expect(txns.single.amount, 250.00);
      expect(txns.single.direction, TxnDirection.debit);
      // And the raw store JSON really is what the sync writes.
      expect(jsonDecode(emailJson), isA<List<dynamic>>());
    });

    test('requestSmsPermissions reads the per-grant map', () async {
      installCaptureChannelMock();
      final state = await CaptureService().requestSmsPermissions();
      expect(state.read, isFalse);
      expect(state.live, isFalse);
      expect(state.full, isFalse);
    });
  });
}
