/// First-run capture onboarding (v1.3, spec §3 screen 1) — the
/// flow the spec promised and the app never had. Before v1.3 the
/// ONLY way SMS permission was ever requested was tapping a small
/// "SMS off" chip on Home, so a user who never found it got no
/// capture at all and no explanation.
///
/// One scrollable page, three channels, each with a plain-language
/// "why" and a live status:
///   1. SMS — history (READ_SMS) + live capture (RECEIVE_SMS),
///      requested together, reported separately.
///   2. Notifications — opens the system listener settings.
///   3. Email — Gmail read-only connect; honestly shown as
///      "not configured in this build" when the build carries no
///      OAuth client id.
/// Finishing (Done or Skip) records onboardingDone in settings;
/// the Home capture banner keeps prompting afterwards until SMS
/// is actually on, so skipping here is never a dead end.
library;

import 'package:flutter/material.dart';

import 'capture.dart';
import 'email_sync.dart';
import 'settings.dart';
import 'theme.dart';

class OnboardingPage extends StatefulWidget {
  final CaptureService capture;
  final KanakkuSettings settings;
  final Future<void> Function(KanakkuSettings) onSettingsChanged;
  const OnboardingPage({
    super.key,
    required this.capture,
    required this.settings,
    required this.onSettingsChanged,
  });

  @override
  State<OnboardingPage> createState() => _OnboardingPageState();
}

class _OnboardingPageState extends State<OnboardingPage>
    with WidgetsBindingObserver {
  late final EmailSyncService _email = EmailSyncService(widget.capture);
  SmsPermissionState _sms = const SmsPermissionState(read: false, live: false);
  bool _notifOn = false;
  EmailSyncStatus? _emailStatus;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _refresh();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  /// Returning from the system notification-settings screen must
  /// re-read the grant — there is no result from that intent.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _refresh();
  }

  Future<void> _refresh() async {
    final read = await widget.capture.hasSmsPermission();
    final live = await widget.capture.hasLiveSmsPermission();
    final notif = await widget.capture.isNotificationAccessEnabled();
    final email = await _email.status();
    if (!mounted) return;
    setState(() {
      _sms = SmsPermissionState(read: read, live: live);
      _notifOn = notif;
      _emailStatus = email;
    });
  }

  Future<void> _enableSms() async {
    final state = await widget.capture.requestSmsPermissions();
    if (!mounted) return;
    setState(() => _sms = state);
  }

  Future<void> _connectEmail() async {
    setState(() => _busy = true);
    final r = await _email.connect();
    if (!mounted) return;
    setState(() => _busy = false);
    if (r.state == EmailSyncState.connected) {
      await widget.onSettingsChanged(
        widget.settings.copyWith(
          emailSyncOn: true,
          emailSyncAccount: r.account,
          emailLastSyncAt: DateTime.now().millisecondsSinceEpoch,
        ),
      );
    }
    await _refresh();
  }

  Future<void> _finish() async {
    await widget.onSettingsChanged(
      widget.settings.copyWith(onboardingDone: true),
    );
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) {
    final emailState = _emailStatus?.state;
    return Scaffold(
      appBar: AppBar(title: const Text('Set up Kanakku')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 28),
        children: [
          Text(
            'Kanakku keeps your accounts by itself',
            style: KanakkuTheme.serif(size: 22),
          ),
          const SizedBox(height: 6),
          Text(
            'It reads your bank\'s own alerts — SMS, app notifications '
            'and email — and turns them into expenses automatically. '
            'Everything is parsed on this phone; your messages never '
            'leave the device.',
            style: TextStyle(color: KanakkuTheme.inkSoft, fontSize: 14),
          ),
          const SizedBox(height: 20),
          _step(
            icon: Icons.sms_outlined,
            title: '1 · Bank SMS',
            why: 'Reads transaction SMS from your banks and UPI apps, '
                'including past messages, and captures new ones the '
                'moment they arrive.',
            status: _sms.full
                ? 'On — history + live capture'
                : _sms.read
                ? 'Partly on — history only; live capture is off'
                : _sms.live
                ? 'Partly on — live only; history import is off'
                : 'Off',
            on: _sms.full,
            action: _sms.full
                ? null
                : FilledButton(
                    onPressed: _enableSms,
                    child: const Text('Allow SMS'),
                  ),
          ),
          _step(
            icon: Icons.notifications_outlined,
            title: '2 · App notifications',
            why: 'Many banks now alert inside their app instead of '
                'texting. This catches the same transactions from '
                'bank and UPI app notifications.',
            status: _notifOn ? 'On' : 'Off',
            on: _notifOn,
            action: _notifOn
                ? null
                : FilledButton(
                    onPressed: () async {
                      await widget.capture.openNotificationSettings();
                    },
                    child: const Text('Open settings'),
                  ),
          ),
          _step(
            icon: Icons.mail_outline,
            title: '3 · Email alerts (Gmail)',
            why: 'Connects your Gmail with read-only access and '
                'catches the bank alert mail SMS can miss. You can '
                'disconnect any time in Settings.',
            status: switch (emailState) {
              EmailSyncState.connected =>
                'Connected — ${_emailStatus!.account}',
              EmailSyncState.notConfigured =>
                'Not configured in this build yet',
              EmailSyncState.error =>
                'Could not check — try again in Settings',
              _ => 'Not connected',
            },
            on: emailState == EmailSyncState.connected,
            action:
                emailState == EmailSyncState.disconnected ||
                    emailState == EmailSyncState.error
                ? FilledButton(
                    onPressed: _busy ? null : _connectEmail,
                    child: Text(_busy ? 'Connecting…' : 'Connect Gmail'),
                  )
                : null,
          ),
          const SizedBox(height: 24),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: KanakkuTheme.orange,
              padding: const EdgeInsets.symmetric(vertical: 14),
            ),
            onPressed: _finish,
            child: const Text('Done'),
          ),
          TextButton(
            onPressed: _finish,
            child: const Text('Skip for now — I\'ll set it up later'),
          ),
          Text(
            'Skipped steps stay available any time in Settings → '
            'Capture, and Home will remind you while SMS is off.',
            textAlign: TextAlign.center,
            style: TextStyle(color: KanakkuTheme.inkSoft, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _step({
    required IconData icon,
    required String title,
    required String why,
    required String status,
    required bool on,
    Widget? action,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: KCard(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              KIconTile(
                icon: icon,
                background: KanakkuTheme.tealSoft,
                foreground: KanakkuTheme.teal,
                size: 40,
                iconSize: 20,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: const TextStyle(
                    fontWeight: FontWeight.w700,
                    fontSize: 15,
                  ),
                ),
              ),
              Icon(
                on ? Icons.check_circle : Icons.circle_outlined,
                color: on ? KanakkuTheme.teal : KanakkuTheme.inkSoft,
                size: 20,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(why, style: TextStyle(color: KanakkuTheme.inkSoft)),
          const SizedBox(height: 6),
          Text(
            status,
            style: TextStyle(
              fontWeight: FontWeight.w600,
              color: on ? KanakkuTheme.teal : KanakkuTheme.inkSoft,
            ),
          ),
          if (action != null) ...[
            const SizedBox(height: 10),
            Align(alignment: Alignment.centerLeft, child: action),
          ],
        ],
      ),
    ),
  );
}
