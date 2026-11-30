import 'dart:convert';
import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import '../app_strings.dart';
import '../network/network_controller.dart';
import '../runner/runner_controller.dart';
import 'tt_dialog.dart';
import 'vpn_strings.dart';

/// The TLS certificates of a server: one compact row per certificate with
/// its state, technical details in a sheet, and the section's actions.
class TtCertificates extends StatelessWidget {
  const TtCertificates({
    required this.runner,
    required this.picker,
    required this.network,
    required this.motion,
    super.key,
  });
  final RunnerController runner;
  final PrivateKeyFilePicker picker;
  final NetworkController network;
  final MotionPreference motion;

  Future<void> _edit(BuildContext context, [Map? certificate]) =>
      showDialog<bool>(
        context: context,
        builder: (_) => TtCertificateDialog(
          runner: runner,
          picker: picker,
          network: network,
          motion: motion,
          certificate: certificate == null
              ? null
              : Map<String, dynamic>.from(certificate),
        ),
        animationStyle: AnimationStyle(
          duration: AppMotion.duration(context, motion),
        ),
      );

  /// Problems of [c] the person has to act on: an error of the last check
  /// or an expiry that renewal has not moved yet.
  static List<String> issues(AppLocalizations l, Map c) => [
    if (c['error'] case final String error) vpnMessage(l, error),
    if ((c['expiresAt'] as num) <
        DateTime.now().millisecondsSinceEpoch / 1000 + 21 * 86400)
      l.ttExpirySoon,
  ];

  void _details(BuildContext context, Map c) {
    final l = AppLocalizations.of(context);
    final problems = issues(l, c);
    Widget row(IconData icon, String title, [String? value]) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon),
      title: Text(title),
      subtitle: value == null ? null : Text(value),
    );
    showAppDetails(
      context,
      title: '${c['domain']}',
      children: [
        if (problems.isNotEmpty)
          AppNotice(
            message: problems.join('\n'),
            error: c['error'] is String,
            margin: EdgeInsets.zero,
          ),
        row(
          Icons.event_outlined,
          l.ttExpiry,
          l.formatEpochSeconds(c['expiresAt'] as num),
        ),
        row(
          Icons.autorenew,
          c['mode'] == 'acme'
              ? l.ttRenewAcme
              : c['mode'] == 'import'
              ? l.ttRenewImport
              : l.ttRenewExternal,
        ),
        if (c['lastSuccess'] case final num at)
          row(Icons.task_alt, l.ttLastSuccess, l.formatEpochSeconds(at)),
        if (c['nextCheck'] case final num at)
          row(Icons.schedule, l.ttNextCheck, l.formatEpochSeconds(at)),
      ],
      actions: [
        // ACME has nothing to edit: its domain is fixed and it renews by
        // itself. Server files and imported PEM can be replaced.
        if (c['mode'] != 'acme')
          TextButton.icon(
            key: const ValueKey('tt-certificate-edit'),
            onPressed: runner.busy
                ? null
                : () {
                    Navigator.pop(context);
                    _edit(context, c);
                  },
            icon: const Icon(Icons.edit_outlined),
            label: Text(l.vpnEdit),
          ),
      ],
    );
  }

  /// Deleting is its own confirmed action, as for an inbound. The server
  /// plans it first and refuses while an endpoint still uses the certificate.
  Future<void> _delete(BuildContext context, Map c) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.maybeOf(context);
    final confirmed = await confirmAppDanger(
      context,
      title: l.ttDeleteCertificate,
      message: l.ttDeleteCertificateHelp,
      confirmLabel: l.vpnDelete,
      cancelLabel: l.sshCancel,
      confirmKey: const ValueKey('tt-certificate-delete-confirm'),
    );
    if (!confirmed) return;
    final payload = <String, Object?>{'id': c['id'], 'remove': true};
    final String code;
    if (!await runner.ensureReady()) {
      code = 'vpn_connection';
    } else {
      final plan = await runner.ttPlan('tt_certificate_plan', payload);
      final submitted = plan.data == null
          ? RunnerCall<RunnerJob>.failed(plan.code)
          : await runner.applyTtJob(
              payload,
              plan.data!,
              kind: 'tt_certificate',
              count: 4,
            );
      code = switch (submitted.data) {
        null => submitted.code,
        final job => await _removed(job, c['id']),
      };
      if (code == 'ok') {
        AppHaptics.deleted();
        return;
      }
    }
    messenger?.showSnackBar(SnackBar(content: Text(vpnMessage(l, code))));
  }

  /// A queued removal is not a removal: `ok` only once the job succeeded and
  /// the certificates read again no longer list [id]; otherwise how the job
  /// ended (or that it still runs).
  Future<String> _removed(RunnerJob job, Object? id) async {
    final ended = await runner.settled(job.id);
    if (ended == null) return 'running';
    if (ended.status != 'succeeded') return ended.status;
    // The controller refreshes the inventory after the job; read it after
    // that refresh. Another operation may still take the runner first: wait
    // for it rather than report the removed certificate as an error.
    var inventory = const RunnerCall<Map<String, dynamic>>.failed(
      RunnerCall.busy,
    );
    for (var i = 0; i < 5 && inventory.code == RunnerCall.busy; i++) {
      await runner.waitUntilIdle();
      inventory = await runner.ttRequest('tt_certificates');
    }
    final listed = inventory.data?['certificates'] as List?;
    if (listed == null) return inventory.code;
    return listed.whereType<Map>().any((c) => c['id'] == id)
        ? 'tt_failed'
        : 'ok';
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: runner,
    builder: (context, _) {
      final l = AppLocalizations.of(context),
          colors = Theme.of(context).colorScheme;
      final certificates =
          (runner.ttCertificates?['certificates'] as List? ?? [])
              .whereType<Map>()
              .toList();
      return AppSettingsSection(
        title: l.ttCertificates,
        count: certificates.isEmpty ? null : certificates.length,
        action: IconButton(
          key: const ValueKey('tt-certificates-refresh'),
          tooltip: l.awgRefresh,
          onPressed: runner.busy
              ? null
              : () => runner.ttRequest('tt_certificates'),
          icon: const Icon(Icons.refresh),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final c in certificates)
              if (issues(l, c) case final problems)
                ListTile(
                  key: ValueKey('tt-certificate-row-${c['id']}'),
                  leading: Icon(
                    problems.isEmpty
                        ? Icons.verified_outlined
                        : Icons.error_outline,
                    color: problems.isEmpty ? null : colors.error,
                  ),
                  title: Text('${c['domain']}'),
                  subtitle: Text(
                    problems.isEmpty
                        ? '${l.ttExpiry}: ${l.formatEpochSeconds(c['expiresAt'] as num)}'
                        : problems.join('\n'),
                    style: problems.isEmpty
                        ? null
                        : TextStyle(color: colors.error),
                  ),
                  onTap: () => _details(context, c),
                  trailing: IconButton(
                    key: ValueKey('tt-certificate-delete-${c['id']}'),
                    icon: const Icon(Icons.delete_outline),
                    tooltip: l.ttDeleteCertificate,
                    onPressed: runner.busy ? null : () => _delete(context, c),
                  ),
                ),
            if (certificates.isNotEmpty) const Divider(),
            ListTile(
              key: const ValueKey('tt-certificate-add'),
              // An action row, not an item: primary, as a text button.
              iconColor: colors.primary,
              textColor: colors.primary,
              leading: const Icon(Icons.add),
              title: Text(l.ttAddCertificate),
              enabled: !runner.busy && runner.installed,
              onTap: () => _edit(context),
            ),
          ],
        ),
      );
    },
  );
}

class TtCertificateDialog extends StatefulWidget {
  const TtCertificateDialog({
    required this.runner,
    required this.picker,
    required this.network,
    required this.motion,
    this.certificate,
    this.newCertificateId,
    this.initialMode = 'files',
    this.initialDomain = '',
    this.initialListen = '0.0.0.0',
    this.initialExpectedIps = const [],
    super.key,
  });
  final Map<String, dynamic>? certificate;
  final String? newCertificateId;
  final String initialMode, initialDomain, initialListen;
  final List<String> initialExpectedIps;
  final RunnerController runner;
  final PrivateKeyFilePicker picker;
  final NetworkController network;
  final MotionPreference motion;
  @override
  State<TtCertificateDialog> createState() => _TtCertificateState();
}

class _TtCertificateState extends State<TtCertificateDialog>
    with TtPlannedState<TtCertificateDialog> {
  @override
  RunnerController get runner => widget.runner;
  @override
  String get planAction => 'tt_certificate_plan';
  @override
  String get jobKind => 'tt_certificate';
  @override
  int get steps => 4;
  late final id =
      widget.certificate?['id'] as String? ??
      widget.newCertificateId ??
      newVpnId();
  late String mode =
      widget.certificate?['mode'] as String? ?? widget.initialMode;
  late final configuration = Map<String, dynamic>.from(
    widget.certificate?['configuration'] as Map? ??
        {
          'domain': widget.initialDomain,
          'listen': widget.initialListen,
          'expectedIps': widget.initialExpectedIps,
        },
  );
  late final fields = {
    for (final k in ['domain', 'listen', 'certificate', 'privateKey'])
      k: TextEditingController(
        text: configuration[k] as String? ?? (k == 'listen' ? '0.0.0.0' : ''),
      ),
  };
  final pem = <String, String>{};
  final names = <String, String>{};
  @override
  void dispose() {
    for (final f in fields.values) {
      f.dispose();
    }
    pem.clear();
    super.dispose();
  }

  Future<void> pick(String kind) async {
    setState(() => busy = true);
    ImportedPrivateKey? file;
    try {
      file = await widget.picker.pick();
      if (file == null || !mounted) return;
      final text = utf8.decode(file.bytes);
      if (!text.contains('-----BEGIN ')) {
        throw const FormatException('tt_certificate_invalid');
      }
      setState(() {
        pem[kind] = text;
        names[kind] = file!.name;
        preview = null;
        payload = null;
        error = null;
      });
    } catch (_) {
      if (mounted) setState(() => error = 'tt_certificate_invalid');
    } finally {
      file?.dispose();
      if (mounted) setState(() => busy = false);
    }
  }

  Widget field(String k, String label, {bool secret = false}) => Padding(
    padding: const EdgeInsets.only(bottom: AppLayout.gap),
    child: TextField(
      key: ValueKey('tt-certificate-$k'),
      controller: fields[k],
      enabled:
          !busy &&
          preview == null &&
          !(k == 'domain' && widget.certificate != null),
      autocorrect: false,
      enableSuggestions: false,
      decoration: InputDecoration(labelText: label),
      onChanged: (_) => changed(),
    ),
  );

  @override
  Map<String, Object?> buildPayload() => {
    'id': id,
    'mode': mode,
    'domain': fields['domain']!.text.trim().toLowerCase(),
    'listen': fields['listen']!.text.trim(),
    'autoDetectIps': mode == 'acme',
    'expectedIps': <String>{
      ...List<String>.from(configuration['expectedIps'] as List? ?? []),
      if (widget.network.inventory?.sshPeer case final IpAddress peer)
        peer.toString(),
    }.take(8).toList(),
    'email': configuration['email'] as String? ?? '',
    'certificate': fields['certificate']!.text.trim(),
    'privateKey': fields['privateKey']!.text.trim(),
    'certificatePem': mode == 'import' ? pem['certificate'] ?? '' : '',
    'privateKeyPem': mode == 'import' ? pem['privateKey'] ?? '' : '',
  };
  @override
  Future<Map<String, Object?>> preparePayload() async {
    if (mode == 'acme' && widget.network.inventory == null) {
      await widget.network.load();
    }
    return buildPayload();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AppFormDialog(
      title: Text(widget.certificate == null ? l.ttAddCertificate : l.vpnEdit),
      content: SizedBox(
        width: 650,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              AppSelectField<String>(
                key: const ValueKey('tt-certificate-mode'),
                value: mode,
                label: l.ttCertificateSource,
                options: [
                  ('files', l.ttServerFiles),
                  ('import', l.ttImportPem),
                  ('acme', l.ttIssueAcme),
                ],
                onChanged: busy || preview != null || widget.certificate != null
                    ? null
                    : (v) {
                        mode = v;
                        changed();
                      },
              ),
              const SizedBox(height: AppLayout.gap),
              field('domain', l.ttDomain),
              if (mode == 'files') ...[
                Text(l.ttFilesHelp),
                for (final c
                    in (runner.ttCertificates?['candidates'] as List? ?? [])
                        .whereType<Map>())
                  TextButton(
                    onPressed: busy || preview != null
                        ? null
                        : () {
                            fields['certificate']!.text =
                                c['certificate'] as String;
                            fields['privateKey']!.text =
                                c['privateKey'] as String;
                            if (widget.certificate == null) {
                              fields['domain']!.text =
                                  (c['domains'] as List).firstOrNull
                                      as String? ??
                                  '';
                            }
                            changed();
                          },
                    child: Text(
                      '${(c['domains'] as List).join(', ')} · ${c['certificate']}',
                    ),
                  ),
                field('certificate', l.vpnCertificate),
                field('privateKey', l.vpnCertificateKey),
              ],
              if (mode == 'import') ...[
                Text(l.ttImportHelp),
                for (final kind in ['certificate', 'privateKey'])
                  OutlinedButton(
                    onPressed: busy || preview != null
                        ? null
                        : () => pick(kind),
                    child: Text(
                      names[kind] ??
                          (kind == 'certificate'
                              ? l.vpnCertificate
                              : l.vpnCertificateKey),
                    ),
                  ),
              ],
              if (mode == 'acme') Text(l.ttAcmeHelp),
              ...status(l),
            ],
          ),
        ),
      ),
      actions: actions(l),
    );
  }
}
