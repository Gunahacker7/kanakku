/// Gmail read-only sync (v1.3, spec §2.3) — the email capture
/// channel. Signs the user in with Google, fetches recent bank
/// alert mail through the Gmail API (read-only scope), and keeps
/// only the messages that parse ON-DEVICE as a transaction or a
/// card bill. Those are written into the native captured-email
/// store, where they join the exact same parser/dedupe pipeline
/// as SMS and notifications (TxnSource.email). No mail content
/// goes anywhere else; parsing and storage are fully on-device.
///
/// Configuration: sign-in needs an OAuth web client id from the
/// project's Google Cloud console, supplied at build time:
///   flutter build apk --dart-define=GMAIL_WEB_CLIENT_ID=`<id>`
/// When it is absent the feature is simply OFF — [isConfigured]
/// is false, every call reports [EmailSyncState.notConfigured],
/// and nothing about sign-in is attempted, so an unconfigured
/// build runs exactly like v1.2. The manual console steps are in
/// the v1.3 release notes.
library;

import 'dart:convert';

import 'package:google_sign_in/google_sign_in.dart';
import 'package:googleapis/gmail/v1.dart' as gmail;
import 'package:http/http.dart' as http;
import 'package:kanakku_parser/kanakku_parser.dart';
import 'package:kanakku_parser/bills.dart';

import 'capture.dart';

enum EmailSyncState { notConfigured, disconnected, connected, error }

class EmailSyncStatus {
  final EmailSyncState state;

  /// Connected account email ('' unless connected).
  final String account;

  /// Human-readable detail for error / disconnected states.
  final String message;

  const EmailSyncStatus(this.state, {this.account = '', this.message = ''});
}

class EmailSyncResult {
  final EmailSyncState state;

  /// Alert messages newly stored by this sync.
  final int added;
  final String account;
  final String message;

  const EmailSyncResult(
    this.state, {
    this.added = 0,
    this.account = '',
    this.message = '',
  });
}

/// http client that stamps Google auth headers on every request
/// (the standard google_sign_in → googleapis bridge).
class _AuthClient extends http.BaseClient {
  final Map<String, String> _headers;
  final http.Client _inner = http.Client();
  _AuthClient(this._headers);

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    request.headers.addAll(_headers);
    return _inner.send(request);
  }

  @override
  void close() => _inner.close();
}

class EmailSyncService {
  final CaptureService _capture;

  EmailSyncService(this._capture);

  /// OAuth web client id, injected at build time. Empty in a
  /// build that has no Google Cloud project behind it.
  static const String webClientId = String.fromEnvironment(
    'GMAIL_WEB_CLIENT_ID',
  );

  bool get isConfigured => webClientId.isNotEmpty;

  /// How far back a sync looks, and the most alert messages the
  /// on-device store keeps (mirrors the native archive cap).
  static const int _windowDays = 30;
  static const int _maxStored = 500;
  static const int _fetchBatch = 50;

  GoogleSignIn? _gsi;
  GoogleSignIn get _signIn => _gsi ??= GoogleSignIn(
    scopes: const [gmail.GmailApi.gmailReadonlyScope],
    serverClientId: webClientId,
  );

  /// Current connection state. Never attempts an interactive
  /// sign-in — a silent restore only.
  Future<EmailSyncStatus> status() async {
    if (!isConfigured) {
      return const EmailSyncStatus(EmailSyncState.notConfigured);
    }
    try {
      final account = _signIn.currentUser ?? await _signIn.signInSilently();
      if (account == null) {
        return const EmailSyncStatus(EmailSyncState.disconnected);
      }
      return EmailSyncStatus(
        EmailSyncState.connected,
        account: account.email,
      );
    } catch (e) {
      return EmailSyncStatus(EmailSyncState.error, message: '$e');
    }
  }

  /// Interactive connect: Google sign-in, then a first sync.
  Future<EmailSyncResult> connect() async {
    if (!isConfigured) {
      return const EmailSyncResult(EmailSyncState.notConfigured);
    }
    try {
      final account = await _signIn.signIn();
      if (account == null) {
        return const EmailSyncResult(
          EmailSyncState.disconnected,
          message: 'Sign-in was cancelled.',
        );
      }
      final r = await syncNow();
      return EmailSyncResult(
        r.state,
        added: r.added,
        account: account.email,
        message: r.message,
      );
    } catch (e) {
      return EmailSyncResult(EmailSyncState.error, message: '$e');
    }
  }

  /// Signs out of Google. Already-captured alerts stay in the
  /// on-device store (they are the user's data); syncing stops.
  Future<void> disconnect() async {
    if (!isConfigured) return;
    try {
      await _signIn.signOut();
    } catch (_) {}
  }

  /// Fetches recent bank-alert mail and stores the ones that
  /// parse. Returns how many were newly stored. Failure-safe:
  /// every failure comes back as an [EmailSyncState.error] result,
  /// never a throw — the Shell calls this during refresh.
  Future<EmailSyncResult> syncNow() async {
    if (!isConfigured) {
      return const EmailSyncResult(EmailSyncState.notConfigured);
    }
    try {
      final account = _signIn.currentUser ?? await _signIn.signInSilently();
      if (account == null) {
        return const EmailSyncResult(EmailSyncState.disconnected);
      }
      final headers = await account.authHeaders;
      final client = _AuthClient(headers);
      try {
        final api = gmail.GmailApi(client);
        final listed = await api.users.messages.list(
          'me',
          q: 'newer_than:${_windowDays}d '
              '(debited OR credited OR debit OR credit OR UPI OR "A/c" '
              'OR "transaction alert")',
          maxResults: _fetchBatch,
        );
        final stored = await _loadStored();
        final knownIds = {
          for (final m in stored) m['id']?.toString() ?? '',
        };
        var added = 0;
        for (final ref in listed.messages ?? const <gmail.Message>[]) {
          final id = ref.id;
          if (id == null || knownIds.contains(id)) continue;
          final msg = await api.users.messages.get(
            'me',
            id,
            format: 'full',
          );
          final record = _recordFrom(msg);
          if (record == null) continue;
          stored.add(record);
          knownIds.add(id);
          added++;
        }
        if (added > 0) {
          stored.sort(
            (a, b) => ((b['ts'] as num?)?.toInt() ?? 0).compareTo(
              (a['ts'] as num?)?.toInt() ?? 0,
            ),
          );
          final trimmed = stored.take(_maxStored).toList();
          final saved = await _capture.saveCapturedEmailsJson(
            jsonEncode(trimmed),
          );
          if (!saved) {
            return EmailSyncResult(
              EmailSyncState.error,
              account: account.email,
              message: 'Could not save the synced mail on this device.',
            );
          }
        }
        return EmailSyncResult(
          EmailSyncState.connected,
          added: added,
          account: account.email,
        );
      } finally {
        client.close();
      }
    } catch (e) {
      return EmailSyncResult(EmailSyncState.error, message: '$e');
    }
  }

  Future<List<Map<String, dynamic>>> _loadStored() async {
    try {
      final decoded = jsonDecode(await _capture.loadCapturedEmailsJson());
      if (decoded is List) {
        return [
          for (final m in decoded)
            if (m is Map) Map<String, dynamic>.from(m),
        ];
      }
    } catch (_) {}
    return [];
  }

  /// Builds a store record from a Gmail message, or null when the
  /// message is not a bank alert the parser can use. The privacy
  /// rule (audit F2, applied to mail): a message is persisted
  /// ONLY when it parses as a transaction or a card bill — no
  /// other mail is ever written to the store.
  Map<String, dynamic>? _recordFrom(gmail.Message msg) {
    final payload = msg.payload;
    if (payload == null) return null;
    var from = '';
    var subject = '';
    for (final h in payload.headers ?? const <gmail.MessagePartHeader>[]) {
      if (h.name?.toLowerCase() == 'from') from = h.value ?? '';
      if (h.name?.toLowerCase() == 'subject') subject = h.value ?? '';
    }
    final text = _plainText(payload).trim();
    if (text.isEmpty) return null;
    final body = subject.isEmpty ? text : '$subject\n$text';
    final ts = int.tryParse(msg.internalDate ?? '') ?? 0;
    final when = ts > 0 ? DateTime.fromMillisecondsSinceEpoch(ts) : null;
    final parsed = KanakkuParser.parse(
      body,
      sender: from,
      source: TxnSource.email,
      receivedAt: when,
    );
    final bill = parsed == null
        ? CardBillParser.parse(
            body,
            sender: from,
            source: TxnSource.email,
            receivedAt: when,
          )
        : null;
    if (parsed == null && bill == null) return null;
    return {
      'id': msg.id ?? '',
      'sender': from,
      'body': body,
      'ts': ts,
    };
  }

  /// Depth-first plain-text extraction: the first text/plain part
  /// wins; a text/html part is used (tags stripped) only when no
  /// plain part exists anywhere.
  String _plainText(gmail.MessagePart part) {
    final plain = _findPart(part, 'text/plain');
    if (plain != null) return plain;
    final html = _findPart(part, 'text/html');
    if (html != null) return _stripHtml(html);
    return '';
  }

  String? _findPart(gmail.MessagePart part, String mime) {
    if (part.mimeType == mime) {
      final data = part.body?.data;
      if (data != null && data.isNotEmpty) return _decode(data);
    }
    for (final sub in part.parts ?? const <gmail.MessagePart>[]) {
      final found = _findPart(sub, mime);
      if (found != null) return found;
    }
    return null;
  }

  static String _decode(String data) {
    try {
      return utf8.decode(
        base64Url.decode(base64Url.normalize(data)),
        allowMalformed: true,
      );
    } catch (_) {
      return '';
    }
  }

  static String _stripHtml(String html) => html
      .replaceAll(RegExp(r'<(script|style)[\s\S]*?</\1>', caseSensitive: false), ' ')
      .replaceAll(RegExp(r'<[^>]+>'), ' ')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&amp;', '&')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();
}
