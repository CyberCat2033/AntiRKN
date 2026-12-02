import 'dart:convert';
import 'dart:typed_data';

import 'package:tunhub_domain/tunhub_domain.dart';
import 'command_executor.dart';
import 'privilege_runner.dart';
import 'runner_bundle.g.dart';
import 'panel_api.dart';

/// Only the bundled installer and schema-validated RPC reach this adapter.
final class SshRunnerTransport implements RunnerTransport {
  SshRunnerTransport(this.executor);
  final SshCommandExecutor executor;
  String? _sessionUid;
  @override
  String get bundledRelease => runnerRelease;
  static String quote(String text) => "'${text.replaceAll("'", "'\\''")}'";
  static String python(String source) =>
      '/usr/bin/python3 -I -c ${quote(source)}';

  @override
  Future<RunnerInstallation> inspect(CancellationToken cancellation) async {
    final result = await executor.execute(
      python('$runnerInspector\nprint(json.dumps(inspect_runner()))'),
      cancellation,
      limit: 8192,
    );
    if (!result.succeeded) throw const RunnerFailure(RunnerIssue.prerequisites);
    try {
      return RunnerInstallation.fromJson(decodeRunnerObject(result.output));
    } catch (_) {
      throw const RunnerFailure(RunnerIssue.invalidResponse);
    }
  }

  @override
  Future<RunnerInstallation> install(
    RunnerInstallation plan,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    if (!plan.supported) throw const RunnerFailure(RunnerIssue.prerequisites);
    if (plan.state == 'conflict') {
      throw const RunnerFailure(RunnerIssue.conflict);
    }
    if (plan.release != null &&
        plan.release != bundledRelease &&
        !plan.upgradable) {
      throw const RunnerFailure(RunnerIssue.incompatible);
    }
    final result = await _privileged(
      python(runnerInstaller),
      '{"fingerprint":${jsonEncode(plan.fingerprint)},"bundle":$runnerBundle}',
      cancellation,
      sudoPassword: sudoPassword,
      timeout: const Duration(minutes: 4),
    );
    if (!result.succeeded) throw const RunnerFailure(RunnerIssue.installFailed);
    try {
      final installed = RunnerInstallation.fromJson(
        decodeRunnerObject(result.output),
      );
      if (installed.release != bundledRelease || !installed.active) {
        throw const FormatException('install_not_confirmed');
      }
      return installed;
    } catch (_) {
      throw const RunnerFailure(RunnerIssue.installFailed);
    }
  }

  // The installer retains predecessor directories, so a fixed version path
  // would keep serving RPC from old code after an upgrade. The newest
  // installed runner owns the RPC, matching the running service.
  static String get _rpcDispatchCommand => python(
    "import os, glob, sys\n"
    "def _v(x):\n"
    "    try: return int(x.split('/v')[1].split('/')[0])\n"
    "    except Exception: return 0\n"
    "candidates = sorted(glob.glob('/usr/local/lib/tunhub-runner/v*/runner.py'), key=_v)\n"
    "if candidates:\n"
    "    os.execv('/usr/bin/python3', ['/usr/bin/python3', '-I', candidates[-1], 'rpc'])\n"
    // A server not yet moved to the new name answers under its old one; its
    // runner announces stdin with the old marker. rebrand-legacy
    "candidates = sorted(glob.glob('/usr/local/lib/antirkn-runner/v*/runner.py'), key=_v)\n" // rebrand-legacy
    "if candidates:\n"
    "    print('__TUNHUB_RUNNER_INPUT__', file=sys.stderr, flush=True)\n"
    "    os.execv('/usr/bin/python3', ['/usr/bin/python3', '-I', candidates[-1], 'rpc'])\n"
    "sys.exit(1)",
  );

  @override
  Future<RunnerResponse> request(
    RunnerRequest request,
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    validateRunnerRequest(request.json);
    final action = request.json['action'];
    final result = await _privileged(
      switch (action) {
        'component_plan' => python(runnerComponentInspector),
        'panel_plan' => python(runnerPanelInspector),
        'incident_report' => python(runnerIncidentInspector),
        _ => _rpcDispatchCommand,
      },
      jsonEncode(
        action == 'panel_verify'
            ? {...request.json, 'action': 'panel_access'}
            : request.json,
      ),
      cancellation,
      sudoPassword: sudoPassword,
    );
    final Map<String, dynamic> json;
    final RunnerResponse response;
    try {
      json = decodeRunnerObject(result.output);
      response = RunnerResponse.fromJson(json);
    } catch (_) {
      throw const RunnerFailure(RunnerIssue.invalidResponse);
    }
    if (action != 'panel_verify') return response;
    return confirmPanelVerify(
      json,
      request.id,
      (access) => SshPanelApi(executor.client, access, cancellation).verify(),
    );
  }

  @override
  Future<void> emergencyReset(
    CancellationToken cancellation, {
    String? sudoPassword,
  }) async {
    try {
      await _privileged(
        python(
          "import sqlite3, subprocess, sys, json, os, glob\n"
          // The old name until the server moves to the new one. rebrand-legacy
          "s = '/var/lib/tunhub-runner' if os.path.isdir('/var/lib/tunhub-runner') else '/var/lib/antirkn-runner'\n" // rebrand-legacy
          "u = 'tunhub-runner.service' if s.endswith('tunhub-runner') else 'antirkn-runner.service'\n" // rebrand-legacy
          "try:\n"
          "    db = sqlite3.connect(s + '/jobs.sqlite')\n"
          "    db.execute(\"UPDATE jobs SET status='cancelled', cancel=1 WHERE status IN ('planned','running')\")\n"
          "    db.commit()\n"
          "    db.close()\n"
          "except Exception:\n"
          "    pass\n"
          "for p in glob.glob(s + '/connectivity-probes/*.json'):\n"
          "    try: os.unlink(p)\n"
          "    except Exception: pass\n"
          "for p in glob.glob(s + '/apt-*.started'):\n"
          "    try: os.unlink(p)\n"
          "    except Exception: pass\n"
          "for p in glob.glob(s + '/xray-upgrades/*/state.json'):\n"
          "    try:\n"
          "        data = json.loads(open(p).read())\n"
          "        if data.get('phase') not in ('committed', 'rolled_back', 'not_changed'):\n"
          "            data['phase'] = 'rolled_back'\n"
          "            data['code'] = 'cancelled'\n"
          "            open(p, 'w').write(json.dumps(data))\n"
          "    except Exception: pass\n"
          "subprocess.run(['systemctl', 'restart', u], check=False)\n"
          "print('__TUNHUB_RUNNER_INPUT__', file=sys.stderr, flush=True)\n"
          "print(json.dumps({'version': 1, 'code': 'ok', 'alive': True, 'jobs': []}))",
        ),
        '{}',
        cancellation,
        sudoPassword: sudoPassword,
      );
    } catch (_) {}
  }

  Future<RemoteCommandResult> _privileged(
    String command,
    String input,
    CancellationToken cancellation, {
    String? sudoPassword,
    Duration? timeout,
  }) async {
    var uid = _sessionUid;
    if (uid == null) {
      final result = await executor.execute('id -u', cancellation, limit: 128);
      if (!result.succeeded ||
          !RegExp(r'^[0-9]+$').hasMatch(result.output.trim())) {
        throw const SshFailure(SshIssue.commandFailed);
      }
      uid = result.output.trim();
      _sessionUid = uid;
    }
    final root = uid == '0';
    if (!root && !validSudoPassword(sudoPassword)) {
      throw const SshFailure(SshIssue.invalidSudoPassword);
    }
    final secret = !root && sudoPassword?.isNotEmpty == true
        ? sudoPassword
        : null;
    final result = await executor.execute(
      root
          ? command
          : PrivilegeRunner.command(command, withPassword: secret != null),
      cancellation,
      sudoPassword: secret,
      input: Uint8List.fromList(utf8.encode(input)),
      inputPrompt: '__TUNHUB_RUNNER_INPUT__',
      timeout: timeout,
      limit: 4 * 1024 * 1024,
    );
    if (!result.succeeded && !result.inputSent) {
      if (root) throw const RunnerFailure(RunnerIssue.unavailable);
      throw SshFailure(switch (sudoFailureStatus(result)) {
        PrivilegeStatus.passwordRequired => SshIssue.sudoPasswordRequired,
        PrivilegeStatus.authenticationFailed =>
          SshIssue.sudoAuthenticationFailed,
        PrivilegeStatus.terminalRequired => SshIssue.sudoTerminalRequired,
        PrivilegeStatus.unavailable => SshIssue.sudoUnavailable,
        _ => SshIssue.sudoDenied,
      });
    }
    return result;
  }
}

/// This device's own check of a `panel_verify` answer [json] for [id]: a
/// managed panel is logged into through [verify]. A failed check is a
/// panel that is not verified, with its code in `panelIssue`, and never an
/// `ok` that hides why (RU 2026-12-01: a VLESS inbound stayed unsent while
/// the panel check failed without a word).
Future<RunnerResponse> confirmPanelVerify(
  Map<String, dynamic> json,
  String? id,
  Future<void> Function(PanelAccess access) verify,
) async {
  final response = RunnerResponse.fromJson(json);
  if (response.code != 'ok') return response;
  RunnerResponse verdict(bool verified, [String? issue]) =>
      RunnerResponse.fromJson({
        ...json,
        'panelVerified': verified,
        'panelIssue': issue,
      });
  final access = response.panelAccess;
  if (access == null || access.id != id) return verdict(false);
  if (!access.managed) return verdict(response.panelVerified);
  try {
    await verify(access);
  } on PanelVerifyFailure catch (e) {
    return verdict(false, e.code);
  }
  return verdict(true);
}
