import 'dart:async';

import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import 'connection_check_view.dart';
import 'reality_search_controller.dart';

/// Opens the search above the REALITY form; the form keeps its draft and
/// receives the chosen target and SNI. However the page closes, its
/// automatic finalist checks stop: the form checks a chosen target itself.
Future<RealityTargetChoice?> showRealityTargetSearch(
  BuildContext context, {
  required RealitySearchController controller,
  required String serverAddress,
  required MotionPreference motion,

  /// The inbound being edited; its connection checks may run on its port.
  RealityCheckInbound? inbound,
}) async {
  // A search still running when the page opens checks its finalists again.
  controller.allowFinalists();
  try {
    return await pushAppPage<RealityTargetChoice>(
      context,
      motion: motion,
      builder: (_) => RealityTargetPage(
        controller: controller,
        serverAddress: serverAddress,
        inbound: inbound,
      ),
    );
  } finally {
    controller.cancelFinalists();
  }
}

enum _Source { neighbors, own }

String realityReasonText(AppLocalizations l, RealityReason r) => switch (r) {
  RealityReason.sameNetwork => l.realityReasonSameNetwork,
  RealityReason.nearbyNetwork => l.realityReasonNearbyNetwork,
  RealityReason.farNetwork => l.realityReasonFarNetwork,
  RealityReason.dnsMatch => l.realityReasonDnsMatch,
  RealityReason.dnsMismatch => l.realityReasonDnsMismatch,
  RealityReason.dnsUnresolved => l.realityReasonDnsUnresolved,
  RealityReason.modernKeyExchange => l.realityReasonModernKeyExchange,
  RealityReason.stable => l.realityReasonStable,
  RealityReason.unstable => l.realityReasonUnstable,
  RealityReason.stabilityNotChecked => l.realityReasonStabilityNotChecked,
  RealityReason.serverNotChecked => l.realityReasonServerNotChecked,
  RealityReason.serverChecked => l.realityReasonServerChecked,
  RealityReason.serverRejected => l.realityReasonServerRejected,
  RealityReason.mihomoWorking => l.realityReasonMihomoWorking,
  RealityReason.mihomoFailed => l.realityReasonMihomoFailed,
  RealityReason.mihomoInconclusive => l.realityReasonMihomoInconclusive,
  RealityReason.redirectNotChecked => l.realityReasonRedirectNotChecked,
  RealityReason.notTls13 => l.realityReasonNotTls13,
  RealityReason.noH2 => l.realityReasonNoH2,
  RealityReason.unsupportedGroup => l.realityReasonUnsupportedGroup,
  RealityReason.certificateInvalid => l.realityReasonCertificateInvalid,
  RealityReason.handshakeFailed => l.realityReasonHandshakeFailed,
  RealityReason.knownCdn => l.realityReasonKnownCdn,
  RealityReason.expiresSoon => l.realityReasonExpiresSoon,
};

/// Measured strengths and problems shown as chips in the details.
const _goodReasons = {
  RealityReason.mihomoWorking,
  RealityReason.serverChecked,
  RealityReason.sameNetwork,
  RealityReason.nearbyNetwork,
  RealityReason.dnsMatch,
  RealityReason.stable,
  RealityReason.modernKeyExchange,
};
const _badReasons = {
  RealityReason.mihomoFailed,
  RealityReason.mihomoInconclusive,
  RealityReason.serverRejected,
  RealityReason.knownCdn,
  RealityReason.notTls13,
  RealityReason.noH2,
  RealityReason.unsupportedGroup,
  RealityReason.certificateInvalid,
  RealityReason.handshakeFailed,
  RealityReason.dnsMismatch,
  RealityReason.unstable,
  RealityReason.expiresSoon,
  RealityReason.farNetwork,
};

/// The short "why" of a card: what helps, then what holds it back.
const _cardReasons = [
  RealityReason.sameNetwork,
  RealityReason.nearbyNetwork,
  RealityReason.modernKeyExchange,
  RealityReason.dnsMatch,
  RealityReason.stable,
  RealityReason.expiresSoon,
  RealityReason.dnsMismatch,
  RealityReason.unstable,
  RealityReason.notTls13,
  RealityReason.noH2,
  RealityReason.unsupportedGroup,
  RealityReason.certificateInvalid,
  RealityReason.handshakeFailed,
  RealityReason.knownCdn,
  RealityReason.serverRejected,
  RealityReason.mihomoFailed,
];

class RealityTargetPage extends StatefulWidget {
  const RealityTargetPage({
    required this.controller,
    required this.serverAddress,
    this.inbound,
    super.key,
  });
  final RealitySearchController controller;

  /// Public IPv4 of the server whose neighbours are searched; '' if unknown.
  final String serverAddress;

  /// The inbound being edited: a connection check runs on its port or on
  /// a high one, as chosen; null = a high port only.
  final RealityCheckInbound? inbound;
  @override
  State<RealityTargetPage> createState() => _RealityTargetPageState();
}

/// Neighbour ranges offered for a search (owner's choice, 2026-12-02): the
/// smallest first and by default, the /24 only on request.
const _prefixes = [26, 24];

/// The pace setting of "Where to search": a remembered pace or none.
enum _Pace {
  ask(null),
  gentle(RealitySearchPace.gentle),
  fast(RealitySearchPace.fast);

  const _Pace(this.pace);
  final RealitySearchPace? pace;
  static _Pace of(RealitySearchPace? pace) =>
      values.firstWhere((v) => v.pace == pace);
}

/// The site setting of "Where to search": a remembered site or none.
enum _Site {
  ask(null),
  server(RealitySearchSite.server),
  device(RealitySearchSite.device);

  const _Site(this.site);
  final RealitySearchSite? site;
  static _Site of(RealitySearchSite? site) =>
      values.firstWhere((v) => v.site == site);
}

/// The IPv4 network of [server] in /[prefix], as `a.b.c.d/prefix`.
String _subnet(IpAddress server, int prefix) {
  final mask = ~((1 << (32 - prefix)) - 1) & 0xffffffff;
  final n = server.bytes.fold<int>(0, (v, b) => v << 8 | b) & mask;
  return '${n >> 24 & 255}.${n >> 16 & 255}.${n >> 8 & 255}.${n & 255}/$prefix';
}

class _RealityTargetPageState extends State<RealityTargetPage> {
  RealitySearchController get c => widget.controller;
  late _Source source = _neighborsPossible ? _Source.neighbors : _Source.own;
  int prefix = _prefixes.first;
  String own = '';
  RealityCandidate? selected;

  bool get _neighborsPossible {
    final ip = IpAddress.tryParse(widget.serverAddress);
    return ip != null &&
        ip.family == IpFamily.ipv4 &&
        ip.category == IpCategory.publicUnicast;
  }

  /// The candidate whose details sheet is open; its result shows there.
  String? _sheetFor;
  bool _wide = false;
  var _seen = 0;

  @override
  void initState() {
    super.initState();
    // Only checks that end from now on are announced.
    _seen = c.finished?.serial ?? 0;
    c.ready.then((_) => c.checkNetwork());
    c.addListener(_finished);
  }

  @override
  void dispose() {
    _cooldownTimer?.cancel();
    c.removeListener(_finished);
    super.dispose();
  }

  /// A check that ended while its details were closed is announced once.
  void _finished() {
    final done = c.finished;
    if (!mounted || done == null || done.serial == _seen) return;
    _seen = done.serial;
    final shown = _wide
        ? (selected?.target.key ?? c.recommended.firstOrNull?.target.key)
        : _sheetFor;
    if (done.key == shown || done.outcome == RealityConnectOutcome.cancelled) {
      return;
    }
    final l = AppLocalizations.of(context);
    final candidate = c.candidates
        .where((x) => x.target.key == done.key)
        .firstOrNull;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(switch (done.outcome) {
          RealityConnectOutcome.works => l.realityConnectSnackWorks(done.sni),
          RealityConnectOutcome.fails => l.realityConnectSnackFails(done.sni),
          RealityConnectOutcome.blocked => l.realityConnectSnackBlocked(
            done.sni,
          ),
          RealityConnectOutcome.cleanupPending => l.realityConnectCleanup,
          _ => l.realityConnectSnackUnknown(done.sni),
        }),
        action: candidate != null && candidate.suitable
            ? SnackBarAction(
                label: l.realitySearchUse,
                onPressed: () => _use(candidate),
              )
            : null,
      ),
    );
  }

  Future<void> _openSheet(
    AppLocalizations l,
    RealityCandidate candidate,
  ) async {
    final key = candidate.target.key;
    _sheetFor = key;
    await showAppDetails(
      context,
      title: candidate.target.sni,
      children: [
        // Live: the check runs and ends while the sheet is open.
        ListenableBuilder(
          listenable: c,
          builder: (_, _) => _details(
            l,
            c.candidates.where((x) => x.target.key == key).firstOrNull ??
                candidate,
            sheet: true,
          ),
        ),
      ],
    );
    if (_sheetFor == key) _sheetFor = null;
  }

  RealitySearchPlan? get plan {
    try {
      return switch (source) {
        _Source.neighbors => RealitySearchPlan.neighbors(
          widget.serverAddress,
          prefix: prefix,
          limit: RealitySearchPlan.hardLimit,
        ),
        _Source.own => RealitySearchPlan.explicit(
          own.split(RegExp(r'[\s,;]+')).where((s) => s.isNotEmpty),
          server: _neighborsPossible ? widget.serverAddress : '',
        ),
      };
    } on FormatException {
      return null;
    }
  }

  void _use(RealityCandidate candidate) =>
      Navigator.of(context).pop(realityChoice(candidate));

  Future<void> _copy(String text) async {
    final l = AppLocalizations.of(context);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await Clipboard.setData(ClipboardData(text: text));
      messenger.showSnackBar(SnackBar(content: Text(l.realitySearchCopied)));
    } catch (_) {
      messenger.showSnackBar(
        SnackBar(content: Text(l.realitySearchCopyFailed)),
      );
    }
  }

  Future<void> _editSource() async {
    final l = AppLocalizations.of(context);
    var nextSource = source, nextPrefix = prefix;
    var nextPace = c.rememberedPace;
    var nextSite = c.rememberedSite;
    final text = TextEditingController(text: own);
    final applied = await showDialog<bool>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AppFormDialog(
          title: Text(l.realitySearchSource),
          content: AppFormFields(
            children: [
              SegmentedButton<_Source>(
                segments: [
                  ButtonSegment(
                    value: _Source.neighbors,
                    label: Text(l.realitySearchNeighbors),
                    enabled: _neighborsPossible,
                  ),
                  ButtonSegment(
                    value: _Source.own,
                    label: Text(l.realitySearchOwn),
                  ),
                ],
                selected: {nextSource},
                onSelectionChanged: (s) =>
                    setDialog(() => nextSource = s.single),
              ),
              if (nextSource == _Source.neighbors)
                AppSelectField<int>(
                  value: nextPrefix,
                  label: l.realitySearchRange,
                  options: [
                    for (final p in _prefixes)
                      (p, l.realitySearchPrefix(p, (1 << (32 - p)) - 2)),
                  ],
                  onChanged: (v) => setDialog(() => nextPrefix = v),
                )
              else ...[
                TextField(
                  key: const ValueKey('reality-search-own'),
                  controller: text,
                  minLines: 3,
                  maxLines: 8,
                  keyboardType: TextInputType.multiline,
                  decoration: InputDecoration(
                    labelText: l.realitySearchOwnAddresses,
                    helperText: l.realitySearchOwnHelp,
                    helperMaxLines: 3,
                  ),
                ),
              ],
              if (c.serverSearch != null)
                AppSelectField<_Site>(
                  key: const ValueKey('reality-search-site'),
                  value: _Site.of(nextSite),
                  label: l.realitySearchSite,
                  options: [
                    (_Site.ask, l.realitySearchPaceAsk),
                    (_Site.server, l.realitySearchOnServer),
                    (_Site.device, l.realitySearchOnDevice),
                  ],
                  onChanged: (v) => setDialog(() => nextSite = v.site),
                ),
              AppSelectField<_Pace>(
                key: const ValueKey('reality-search-pace'),
                value: _Pace.of(nextPace),
                label: l.realitySearchPace,
                options: [
                  (_Pace.ask, l.realitySearchPaceAsk),
                  (_Pace.gentle, l.realitySearchGentle),
                  (_Pace.fast, l.realitySearchFast),
                ],
                onChanged: (v) => setDialog(() => nextPace = v.pace),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(l.uiApply),
            ),
          ],
        ),
      ),
    );
    final value = text.text;
    text.dispose();
    if (applied != true || !mounted) return;
    setState(() {
      source = nextSource;
      prefix = nextPrefix;
      own = value;
    });
    if (nextPace != c.rememberedPace) unawaited(c.rememberPace(nextPace));
    if (nextSite != c.rememberedSite) unawaited(c.rememberSite(nextSite));
  }

  String _phase(AppLocalizations l, RealitySearchState s) => switch (s.phase) {
    RealitySearchPhase.discovery => l.realitySearchDiscovery,
    RealitySearchPhase.confirmation => l.realitySearchConfirmation,
    RealitySearchPhase.stability => l.realitySearchStability,
    RealitySearchPhase.done => l.realitySearchDone,
    RealitySearchPhase.cancelled => l.realitySearchCancelled,
    RealitySearchPhase.failed => l.realitySearchFailed,
    RealitySearchPhase.networkChanged => l.realitySearchNetworkChanged,
  };

  Widget _sourceCard(AppLocalizations l) {
    final p = plan;
    final subtitle = p == null
        ? l.realitySearchNoAddresses
        : [
            if (source == _Source.neighbors) _subnet(p.server!, prefix),
            l.realitySearchAddresses(p.addresses.length),
            if (c.serverSearch != null)
              if (c.rememberedSite case final site?) _siteName(l, site),
            if (c.rememberedPace case final pace?) ...[
              switch (pace) {
                RealitySearchPace.gentle => l.realitySearchGentle,
                RealitySearchPace.fast => l.realitySearchFast,
              },
              _paceTime(l, p, pace, c.rememberedSite ?? _defaultSite),
            ],
          ].join(' · ');
    return Card.filled(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      child: ListTile(
        key: const ValueKey('reality-search-source'),
        leading: const Icon(Icons.hub_outlined),
        title: Text(
          source == _Source.neighbors
              ? l.realitySearchNeighbors
              : l.realitySearchOwn,
        ),
        subtitle: Text(subtitle),
        trailing: TextButton(
          onPressed: c.running ? null : _editSource,
          child: Text(l.realitySearchChange),
        ),
      ),
    );
  }

  /// Without a server engine only this device can search.
  RealitySearchSite get _defaultSite => c.serverSearch == null
      ? RealitySearchSite.device
      : RealitySearchSite.server;

  String _siteName(AppLocalizations l, RealitySearchSite site) =>
      switch (site) {
        RealitySearchSite.server => l.realitySearchOnServer,
        RealitySearchSite.device => l.realitySearchOnDevice,
      };

  /// A new search runs where and at the pace remembered, or asks first;
  /// dismissing the question starts nothing (owner, 2026-12-02).
  Future<void> _start(AppLocalizations l, RealitySearchPlan plan) async {
    var pace = c.rememberedPace;
    var site = c.serverSearch == null ? _defaultSite : c.rememberedSite;
    if (pace == null || site == null) {
      final picked = await _askHow(
        l,
        plan,
        pace: pace ?? RealitySearchPace.gentle,
        site: site ?? _defaultSite,
      );
      if (picked == null || !mounted) return;
      pace = picked.pace;
      site = picked.site;
      if (picked.remember) {
        unawaited(c.rememberPace(pace));
        if (c.serverSearch != null) unawaited(c.rememberSite(site));
      }
    }
    if (c.running) return;
    await c.start(plan, pace: pace, site: site);
  }

  String _paceTime(
    AppLocalizations l,
    RealitySearchPlan plan,
    RealitySearchPace pace,
    RealitySearchSite site,
  ) => _estimate(
    l,
    realitySearchEstimate(
      plan.addresses.length,
      c.search.pacing(pace),
      site: site,
    ),
  );

  Future<({RealitySearchPace pace, RealitySearchSite site, bool remember})?>
  _askHow(
    AppLocalizations l,
    RealitySearchPlan plan, {
    required RealitySearchPace pace,
    required RealitySearchSite site,
  }) {
    var remember = false;
    return showDialog<
      ({RealitySearchPace pace, RealitySearchSite site, bool remember})
    >(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, setDialog) => AppFormDialog(
          icon: Icons.travel_explore,
          title: Text(l.realitySearchHow),
          subtitle: l.realitySearchHowHelp,
          content: AppSpotlightTarget(
            id: 'reality-search-how',
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (c.serverSearch != null) ...[
                  AppSectionHeading(
                    title: l.realitySearchSite,
                    subheader: true,
                  ),
                  AppOptionCard(
                    key: const ValueKey('reality-site-server'),
                    icon: Icons.dns_outlined,
                    title: l.realitySearchOnServer,
                    badge: l.realitySearchRecommended,
                    description: l.realitySearchOnServerHelp,
                    selected: site == RealitySearchSite.server,
                    onTap: () =>
                        setDialog(() => site = RealitySearchSite.server),
                  ),
                  const SizedBox(height: 12),
                  AppOptionCard(
                    key: const ValueKey('reality-site-device'),
                    icon: Icons.smartphone_outlined,
                    title: l.realitySearchOnDevice,
                    description: l.realitySearchOnDeviceHelp,
                    caution: l.realitySearchOnDeviceCaution,
                    selected: site == RealitySearchSite.device,
                    onTap: () =>
                        setDialog(() => site = RealitySearchSite.device),
                  ),
                  const SizedBox(height: 8),
                ],
                AppSectionHeading(title: l.realitySearchPace, subheader: true),
                AppOptionCard(
                  key: const ValueKey('reality-pace-gentle'),
                  icon: Icons.hourglass_bottom,
                  title: l.realitySearchGentle,
                  badge: _paceTime(l, plan, RealitySearchPace.gentle, site),
                  description: l.realitySearchGentleHelp,
                  selected: pace == RealitySearchPace.gentle,
                  onTap: () => setDialog(() => pace = RealitySearchPace.gentle),
                ),
                const SizedBox(height: 12),
                AppOptionCard(
                  key: const ValueKey('reality-pace-fast'),
                  icon: Icons.bolt,
                  title: l.realitySearchFast,
                  badge: _paceTime(l, plan, RealitySearchPace.fast, site),
                  description: l.realitySearchFastHelp,
                  caution: l.realitySearchFastCaution,
                  selected: pace == RealitySearchPace.fast,
                  onTap: () => setDialog(() => pace = RealitySearchPace.fast),
                ),
                const SizedBox(height: 8),
                CheckboxListTile(
                  key: const ValueKey('reality-pace-remember'),
                  value: remember,
                  onChanged: (v) => setDialog(() => remember = v ?? false),
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  title: Text(l.realitySearchRemember),
                  subtitle: Text(l.realitySearchRememberHelp),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: Text(MaterialLocalizations.of(context).cancelButtonLabel),
            ),
            AppSpotlightTarget(
              id: 'reality-search-how-start',
              child: FilledButton.icon(
                key: const ValueKey('reality-pace-start'),
                onPressed: () => Navigator.pop(context, (
                  pace: pace,
                  site: site,
                  remember: remember,
                )),
                icon: const Icon(Icons.travel_explore),
                label: Text(l.realitySearchStart),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// Seconds up to a minute and a half, whole minutes after it.
  String _estimate(AppLocalizations l, Duration d) => d.inSeconds < 90
      ? l.realitySearchAbout(d.inSeconds)
      : l.realitySearchAboutMinutes((d.inSeconds / 60).round());

  /// A local time of day, as the platform writes it.
  String _clock(DateTime at) => MaterialLocalizations.of(
    context,
  ).formatTimeOfDay(TimeOfDay.fromDateTime(at.toLocal()));

  /// Rebuilds once the cooldown ends, so its notice does not outlive it.
  Timer? _cooldownTimer;
  DateTime? _cooldownFor;
  void _watchCooldown(DateTime? until) {
    if (until == _cooldownFor) return;
    _cooldownFor = until;
    _cooldownTimer?.cancel();
    final left = until?.difference(c.clock());
    if (left == null || left <= Duration.zero) return;
    _cooldownTimer = Timer(left, () {
      if (mounted) setState(() {});
    });
  }

  List<Widget> _notices(AppLocalizations l) {
    final net = c.state?.network;
    final cooldown = c.cooldownUntil;
    _watchCooldown(cooldown);
    final onServer = c.running && c.site == RealitySearchSite.server;
    return [
      if (onServer)
        AppNotice(
          key: const ValueKey('reality-search-on-server'),
          icon: c.waitingForServer
              ? Icons.cloud_off_outlined
              : Icons.cloud_done_outlined,
          message: c.waitingForServer
              ? l.realitySearchServerWaiting
              : l.realitySearchServerRunning,
        ),
      if (cooldown != null)
        AppNotice(
          key: const ValueKey('reality-search-cooldown'),
          icon: Icons.schedule,
          title: l.realitySearchCooldownTitle(_clock(cooldown)),
          message: l.realitySearchCooldownBody,
        ),
      if (!_neighborsPossible)
        AppNotice(message: l.realitySearchNoServerAddress),
      if (net != null && !net.measuresDevice)
        AppNotice(message: l.realitySearchVpn, icon: Icons.vpn_lock_outlined),
      if (c.otherNetwork)
        AppNotice(message: l.realitySearchOtherNetwork, icon: Icons.history),
      if (c.storeFailed) AppNotice(message: l.realitySearchStoreFailed),
      if (c.serverUnavailable)
        AppNotice(
          message: l.realitySearchServerUnavailable,
          icon: Icons.cloud_off_outlined,
        ),
    ];
  }

  Widget _progress(AppLocalizations l) {
    final s = c.state;
    final ready = !c.running && plan != null;
    final start = AppSpotlightTarget(
      // A disabled button is no step for a guide to point at.
      id: ready ? 'reality-search-start' : 'reality-search-start-off',
      child: FilledButton.icon(
        key: const ValueKey('reality-search-start'),
        onPressed: ready ? () => _start(l, plan!) : null,
        icon: const Icon(Icons.travel_explore),
        label: Text(s == null ? l.realitySearchStart : l.realitySearchRestart),
      ),
    );
    if (s == null) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: AppActionRow(children: [start]),
      );
    }
    final total = s.total;
    // Suitability is known only after the SNI check; until its first answer
    // the count of addresses waiting for it is the real number, not 0.
    final status = s.pairs.isEmpty && s.phase != RealitySearchPhase.done
        ? l.realitySearchFoundToCheck(s.tlsFound, s.sniCandidates)
        : l.realitySearchFound(s.tlsFound, c.recommended.length);
    if (!c.running && c.connecting.isNotEmpty) {
      return AppProgressCard(
        title: l.realitySearchConnecting,
        icon: Icons.network_check,
        status: l.realitySearchConnectingHelp,
      );
    }
    if (!c.running && c.checking.isNotEmpty) {
      return AppProgressCard(
        title: l.realitySearchServerChecking,
        icon: Icons.dns_outlined,
        status: status,
      );
    }
    if (!c.running) {
      // A stopped or finished search has no running indicator.
      final theme = Theme.of(context);
      return Card.filled(
        margin: const EdgeInsets.only(bottom: 12),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_phase(l, s), style: theme.textTheme.titleMedium),
              Text(status, style: theme.textTheme.bodyMedium),
              if (s.phase == RealitySearchPhase.failed &&
                  c.site == RealitySearchSite.server)
                Text(
                  l.realitySearchServerFailed,
                  style: theme.textTheme.bodyMedium,
                ),
              if (s.phase == RealitySearchPhase.failed)
                Text(
                  l.realitySearchFailedCode(s.code),
                  style: theme.textTheme.bodySmall,
                ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (c.resumable)
                    FilledButton(
                      key: const ValueKey('reality-search-resume'),
                      onPressed: c.resume,
                      child: Text(l.realitySearchResume),
                    ),
                  start,
                ],
              ),
            ],
          ),
        ),
      );
    }
    return AppProgressCard(
      title: _phase(l, s),
      icon: Icons.travel_explore,
      value: total > 0 ? s.processed / total : null,
      step: total > 0 ? '${s.processed}/$total' : null,
      status: status,
      actions: [
        AppSpotlightTarget(
          id: 'reality-search-stop',
          child: OutlinedButton(
            key: const ValueKey('reality-search-stop'),
            onPressed: c.stop,
            child: Text(l.realitySearchStop),
          ),
        ),
      ],
    );
  }

  /// [first]: the best suitable site, the one the guide points at.
  Widget _card(
    AppLocalizations l,
    RealityCandidate candidate,
    bool wide, {
    bool first = false,
  }) {
    final theme = Theme.of(context);
    final reasons = [
      for (final r in _cardReasons)
        if (candidate.reasons.contains(r)) realityReasonText(l, r),
    ].take(3).join(' · ');
    final isSelected = wide && selected?.target == candidate.target;
    return Card.filled(
      key: ValueKey('reality-candidate-${candidate.target.key}'),
      margin: const EdgeInsets.only(bottom: 8),
      clipBehavior: Clip.antiAlias,
      color: isSelected ? theme.colorScheme.secondaryContainer : null,
      child: InkWell(
        onTap: () => wide
            ? setState(() => selected = candidate)
            : _openSheet(l, candidate),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      candidate.target.sni,
                      style: theme.textTheme.titleMedium,
                    ),
                  ),
                  if (candidate.suitable)
                    Semantics(
                      label: l.realitySearchScore(candidate.score),
                      child: ExcludeSemantics(
                        child: Text(
                          '${candidate.score}',
                          style: theme.textTheme.titleMedium?.copyWith(
                            color: theme.colorScheme.primary,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              if (reasons.isNotEmpty)
                Text(reasons, style: theme.textTheme.bodyMedium),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  StatusChip(
                    label: l.realityLevelTls,
                    icon: Icons.lock_outline,
                  ),
                  if (candidate.level.index >= RealityLevel.confirmed.index)
                    StatusChip(
                      label: l.realityLevelPair,
                      icon: Icons.verified_outlined,
                    ),
                  if (candidate.suitable)
                    StatusChip(
                      label: l.realityLevelCriteria,
                      icon: Icons.task_alt,
                    ),
                  if (candidate.level == RealityLevel.mihomoChecked)
                    StatusChip(
                      label: l.realityLevelMihomo,
                      icon: Icons.check_circle_outline,
                    ),
                  if (candidate.fromMihomo?.status ==
                      RealityMihomoStatus.failed)
                    StatusChip(
                      label: l.realityLevelMihomoFailed,
                      icon: Icons.error_outline,
                      error: true,
                    ),
                  if (candidate.fromServer?.feasible == true)
                    StatusChip(
                      label: switch (candidate.fromServer?.latency) {
                        final latency? => l.realityLevelServerTime(
                          latency.inMilliseconds,
                        ),
                        null => l.realityLevelServer,
                      },
                      icon: Icons.dns_outlined,
                    ),
                ],
              ),
              if (candidate.suitable) ...[
                const SizedBox(height: 8),
                AppSpotlightTarget(
                  id: first
                      ? 'reality-use-first'
                      : 'reality-use-${candidate.target.key}',
                  child: FilledButton.tonal(
                    key: ValueKey('reality-use-${candidate.target.key}'),
                    onPressed: () => _use(candidate),
                    child: Text(l.realitySearchUse),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _details(
    AppLocalizations l,
    RealityCandidate candidate, {
    bool sheet = false,
  }) {
    final theme = Theme.of(context), scheme = theme.colorScheme;
    final p = candidate.confirmation, cert = p.certificate;
    final local = MaterialLocalizations.of(context);
    final server = candidate.fromServer?.latency?.inMilliseconds;
    Widget row(String label, String value) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            flex: 3,
            child: SelectableText(
              value.isEmpty ? '—' : value,
              style: theme.textTheme.bodyMedium,
            ),
          ),
        ],
      ),
    );
    // Only what was measured: "not checked" reasons stay out of the way.
    final good = [
      for (final r in candidate.reasons)
        if (_goodReasons.contains(r)) r,
    ];
    final bad = [
      for (final r in candidate.reasons)
        if (_badReasons.contains(r)) r,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        row(l.vpnTarget, realityChoice(candidate).target),
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final value in ['TLS ${p.version}', p.alpn, p.group])
                if (value.trim().isNotEmpty && value != 'TLS ')
                  StatusChip(label: value, icon: Icons.lock_outline),
            ],
          ),
        ),
        row(
          l.realityDetailsLatency,
          server == null
              ? l.realityDetailsLatencyDevice(p.tls.inMilliseconds)
              : l.realityDetailsLatencyBoth(p.tls.inMilliseconds, server),
        ),
        if (cert != null)
          row(
            l.realityCertificate,
            l.realityDetailsCertificate(
              cert.issuer.isEmpty ? '—' : cert.issuer,
              local.formatMediumDate(cert.notAfter),
            ),
          ),
        if (good.isNotEmpty || bad.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(l.realitySearchWhy, style: theme.textTheme.titleSmall),
          const SizedBox(height: 6),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final r in bad)
                StatusChip(
                  label: realityReasonText(l, r),
                  icon: Icons.error_outline,
                  error: true,
                ),
              for (final r in good)
                StatusChip(label: realityReasonText(l, r), icon: Icons.check),
            ],
          ),
        ],
        AppExpansionTile(
          key: ValueKey('reality-more-${candidate.target.key}'),
          title: Text(l.realityDetailsMore),
          tilePadding: EdgeInsets.zero,
          // Clear of the rounded clip and the divider under the last line.
          childrenPadding: const EdgeInsets.only(bottom: AppLayout.gap),
          expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            row(
              l.realitySearchVerifiedAddress,
              realityVerifiedAddress(candidate),
            ),
            row(l.vpnSni, candidate.target.sni),
            row(l.realitySearchDns, switch (p.dns) {
              TlsDnsCheck.match => l.realityReasonDnsMatch,
              TlsDnsCheck.mismatch => l.realityReasonDnsMismatch,
              _ => l.realityReasonDnsUnresolved,
            }),
            if (cert != null) row(l.realitySearchNames, cert.names.join(', ')),
            for (final r in candidate.reasons)
              if (!_goodReasons.contains(r) && !_badReasons.contains(r))
                Text(
                  realityReasonText(l, r),
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
          ],
        ),
        if (candidate.suitable &&
            candidate.fromServer == null &&
            c.checkFromServer != null) ...[
          const SizedBox(height: 16),
          OutlinedButton.icon(
            key: ValueKey('reality-server-${candidate.target.key}'),
            onPressed: c.running || c.checking.contains(candidate.target.key)
                ? null
                : () => c.checkOnServer(candidate),
            icon: const Icon(Icons.dns_outlined),
            label: Text(l.realitySearchServerCheck),
          ),
        ],
        if ((candidate.suitable || candidate.suitableBeforeConnection) &&
            c.checkConnection != null) ...[
          const SizedBox(height: 16),
          _connection(l, candidate),
        ],
        if (candidate.suitable) ...[
          const SizedBox(height: 16),
          FilledButton(
            key: ValueKey('reality-details-use-${candidate.target.key}'),
            onPressed: () {
              if (sheet) Navigator.of(context).pop();
              _use(candidate);
            },
            child: Text(l.realitySearchUse),
          ),
        ] else if (candidate.suitableBeforeConnection) ...[
          const SizedBox(height: 16),
          FilledButton.tonal(
            key: ValueKey('reality-details-use-${candidate.target.key}'),
            onPressed: () {
              if (sheet) Navigator.of(context).pop();
              _use(candidate);
            },
            child: Text(l.realitySearchUseAnyway),
          ),
        ],
      ],
    );
  }

  /// Asks where to check when the inbound has a port: there (as clients
  /// connect; a saved inbound on it is lent) or on a high port.
  Future<void> _check(RealityCandidate candidate) async {
    final inbound = widget.inbound, port = inbound?.port;
    var place = RealityCheckPort.high;
    if (inbound != null && port != null) {
      final l = AppLocalizations.of(context);
      final chosen = await showAppChoice<RealityCheckPort>(
        context,
        title: l.realityConnectWhereTitle,
        message: l.realityConnectWhereMessage,
        value: c.place,
        options: [
          (RealityCheckPort.inbound, l.realityConnectOnInbound(port)),
          (RealityCheckPort.high, l.realityConnectOnHigh),
        ],
        descriptions: {
          RealityCheckPort.inbound: inbound.lends
              ? l.realityConnectOnInboundLendHelp
              : l.realityConnectOnInboundHelp,
          RealityCheckPort.high: l.realityConnectOnHighHelp,
        },
      );
      if (chosen == null || !mounted) return;
      place = c.place = chosen;
    }
    await c.checkWithMihomo(candidate, inbound: inbound?.at(place));
  }

  /// The connection check in place of its button: steps while it runs,
  /// then its result and "Check again".
  Widget _connection(AppLocalizations l, RealityCandidate candidate) {
    final theme = Theme.of(context), key = candidate.target.key;
    final stage = c.connecting[key];
    // The pause after the last check of the server counts down in place,
    // on the page and in the details sheet alike.
    Widget start(String label) => _Countdown(
      until: c.nextCheckAt,
      clock: c.clock,
      builder: (context, left) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          OutlinedButton.icon(
            key: ValueKey('reality-connect-$key'),
            onPressed: c.running || c.connecting.isNotEmpty || left > 0
                ? null
                : () => _check(candidate),
            icon: const Icon(Icons.network_check),
            label: Text(label),
          ),
          if (left > 0 && c.connecting.isEmpty)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                l.realitySearchConnectWait(left),
                key: ValueKey('reality-connect-wait-$key'),
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
    final outcome =
        c.outcomes[key] ??
        switch (candidate.fromMihomo?.status) {
          RealityMihomoStatus.working => RealityConnectOutcome.works,
          RealityMihomoStatus.failed => RealityConnectOutcome.fails,
          RealityMihomoStatus.inconclusive
              when candidate.fromMihomo?.code == realityCooldownCode =>
            RealityConnectOutcome.blocked,
          RealityMihomoStatus.inconclusive => RealityConnectOutcome.unknown,
          null => null,
        };
    final Widget child;
    if (stage != null) {
      final cancelling = c.cancelling.contains(key);
      child = AppOperationStatus(
        key: const ValueKey('running'),
        tone: AppOperationTone.running,
        title: l.realitySearchConnecting,
        step: stage,
        steps: [
          stage > 0 ? l.realityConnectStepCreated : l.realityConnectStepCreate,
          stage > 1
              ? l.realityConnectStepDownloaded
              : l.realityConnectStepDownload,
          l.realityConnectStepRemove,
        ],
        actions: [
          TextButton(
            key: ValueKey('reality-connect-cancel-$key'),
            onPressed: cancelling ? null : () => c.cancelConnection(key),
            child: Text(
              cancelling ? l.realityConnectCancelling : l.realityConnectCancel,
            ),
          ),
        ],
      );
    } else if (outcome == null) {
      child = Column(
        key: const ValueKey('idle'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          start(l.realitySearchConnect),
          Text(l.realitySearchConnectHelp, style: theme.textTheme.bodySmall),
        ],
      );
    } else {
      final took = candidate.fromMihomo?.duration;
      final seconds = took == null
          ? null
          : (took.inMilliseconds / 1000)
                .toStringAsFixed(1)
                .replaceAll(
                  '.',
                  Localizations.localeOf(context).languageCode == 'ru'
                      ? ','
                      : '.',
                );
      final (tone, title, message) = switch (outcome) {
        RealityConnectOutcome.works => (
          AppOperationTone.success,
          l.realityConnectWorks,
          seconds == null
              ? l.realityConnectWorksHelp
              : l.realityConnectWorksTime(seconds),
        ),
        RealityConnectOutcome.fails => (
          AppOperationTone.failure,
          l.realityConnectFails,
          l.realityConnectFailsHelp,
        ),
        RealityConnectOutcome.blocked => (
          AppOperationTone.neutral,
          l.realityConnectBlocked,
          l.realityConnectBlockedHelp(
            _clock(
              (candidate.fromMihomo?.at ?? DateTime.now()).add(
                realitySearchCooldown,
              ),
            ),
          ),
        ),
        RealityConnectOutcome.unknown => (
          AppOperationTone.neutral,
          l.realityConnectUnknown,
          l.realityConnectUnknownHelp,
        ),
        RealityConnectOutcome.cancelled => (
          AppOperationTone.neutral,
          l.realityConnectCancelled,
          l.realityConnectCancelledHelp,
        ),
        RealityConnectOutcome.cleanupPending => (
          AppOperationTone.failure,
          l.realityConnectCleanup,
          l.realityConnectCleanupHelp,
        ),
      };
      // A stopped check or an unconfirmed removal saved nothing: the saved
      // check, if any, is an earlier one.
      final saved =
          outcome == RealityConnectOutcome.cancelled ||
              outcome == RealityConnectOutcome.cleanupPending
          ? null
          : candidate.fromMihomo;
      final small = theme.textTheme.bodySmall?.copyWith(
        color: theme.colorScheme.outline,
      );
      // A working pair shows only the UDP warning, if any.
      final step =
          saved?.status == RealityMihomoStatus.working &&
              saved?.step != ConnectionCheckStep.udp
          ? null
          : saved?.step;
      final port = saved?.port, formPort = saved?.formPort;
      child = Column(
        key: ValueKey('result-${outcome.name}'),
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AppOperationStatus(tone: tone, title: title, message: message),
          if (step != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                [
                  if (step == ConnectionCheckStep.udp) l.connectionUdpOnly,
                  connectionStepText(l, step),
                  if (saved!.failure.isNotEmpty) l.technicalCode(saved.failure),
                ].join('\n'),
                key: ValueKey('reality-connect-step-$key'),
                style: small,
              ),
            ),
          if (port != null)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                formPort == null
                    ? l.realityConnectHighPort(port)
                    : port == formPort
                    ? l.realityConnectFormPort(port)
                    : l.realityConnectOtherPort(port, formPort),
                key: ValueKey('reality-connect-port-$key'),
                style: small,
              ),
            ),
          const SizedBox(height: 8),
          start(l.realityConnectAgain),
        ],
      );
    }
    final duration = AppMotion.duration(context, MotionPreference.system);
    return _Reveal(
      state: '${stage ?? outcome?.name ?? 'idle'}',
      child: AppAnimatedSize(
        motion: MotionPreference.system,
        child: duration == Duration.zero
            ? child
            : AnimatedSwitcher(duration: duration, child: child),
      ),
    );
  }

  List<Widget> _results(AppLocalizations l, bool wide) {
    final s = c.state;
    if (s == null) return const [];
    // One list per build: candidates are recomputed on every read.
    final all = c.candidates;
    final best = all.where((x) => x.suitable).take(3).toList();
    final rest = all.where((x) => !best.contains(x)).toList();
    return [
      if (best.isNotEmpty) ...[
        AppSectionHeading(title: l.realitySearchRecommended),
        for (final x in best) _card(l, x, wide, first: x == best.first),
      ] else if (s.phase == RealitySearchPhase.done)
        AppEmptyState(
          title: l.realitySearchNothing,
          message: l.realitySearchNothingHelp,
          icon: Icons.search_off,
        ),
      if (rest.isNotEmpty) ...[
        AppSectionHeading(title: l.realitySearchOthers, count: rest.length),
        for (final x in rest) _card(l, x, wide),
      ],
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return Scaffold(
      body: SafeArea(
        child: ListenableBuilder(
          listenable: c,
          builder: (context, _) => Column(
            children: [
              AppPageHeader(
                leading: IconButton(
                  tooltip: l.uiBack,
                  onPressed: () => Navigator.of(context).maybePop(),
                  icon: const Icon(Icons.arrow_back),
                ),
                // Tells a guide that the search is open.
                title: AppSpotlightTarget(
                  id: 'reality-search',
                  child: Text(l.realitySearchTitle),
                ),
                actions: [
                  if (c.candidates.isNotEmpty)
                    AppMoreMenu(
                      tooltip: l.realitySearchExport,
                      children: [
                        AppMenuItem(
                          label: l.realitySearchCopyJson,
                          icon: Icons.data_object,
                          onPressed: () => _copy(c.exportJson()),
                        ),
                        AppMenuItem(
                          label: l.realitySearchCopyCsv,
                          icon: Icons.table_chart_outlined,
                          onPressed: () => _copy(c.exportCsv()),
                        ),
                      ],
                    ),
                ],
              ),
              Expanded(
                child: LayoutBuilder(
                  builder: (context, box) {
                    final wide = _wide = box.maxWidth >= AppLayout.expanded;
                    final pad = AppLayout.screenPadding(context);
                    final list = ListView(
                      padding: pad,
                      children: [
                        _sourceCard(l),
                        ..._notices(l),
                        _progress(l),
                        ..._results(l, wide),
                      ],
                    );
                    if (!wide) return list;
                    final shown =
                        selected != null &&
                            c.candidates.any(
                              (x) => x.target == selected!.target,
                            )
                        ? c.candidates.firstWhere(
                            (x) => x.target == selected!.target,
                          )
                        : c.recommended.firstOrNull;
                    return Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(child: list),
                        Expanded(
                          child: ListView(
                            padding: pad,
                            children: [
                              if (shown != null) ...[
                                AppSectionHeading(title: shown.target.sni),
                                _details(l, shown),
                              ] else
                                AppEmptyState(
                                  title: l.realitySearchPick,
                                  icon: Icons.touch_app_outlined,
                                ),
                            ],
                          ),
                        ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Scrolls its child fully into view when [state] changes, so a block that
/// grows at the bottom of a sheet or pane stays visible.
class _Reveal extends StatefulWidget {
  const _Reveal({required this.state, required this.child});
  final String state;
  final Widget child;
  @override
  State<_Reveal> createState() => _RevealState();
}

class _RevealState extends State<_Reveal> {
  @override
  void didUpdateWidget(_Reveal old) {
    super.didUpdateWidget(old);
    if (old.state == widget.state) return;
    // After the size animation, so the whole block is measured.
    final wait = AppMotion.duration(context, MotionPreference.system);
    Future<void>.delayed(wait, () {
      if (!mounted) return;
      Scrollable.ensureVisible(
        context,
        alignment: 1,
        alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: wait,
        curve: AppMotion.curve,
      );
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}

/// Builds [builder] with the whole seconds left until [until] (0 once it
/// passed, or without it), again every second while any are left.
class _Countdown extends StatefulWidget {
  const _Countdown({
    required this.until,
    required this.clock,
    required this.builder,
  });
  final DateTime? until;
  final DateTime Function() clock;
  final Widget Function(BuildContext context, int left) builder;
  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> {
  Timer? _timer;

  int get _left {
    final until = widget.until;
    if (until == null) return 0;
    final ms = until.difference(widget.clock()).inMilliseconds;
    return ms <= 0 ? 0 : (ms / 1000).ceil();
  }

  void _arm() {
    _timer?.cancel();
    _timer = null;
    if (_left == 0) return;
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      setState(() {});
      if (_left == 0) {
        _timer?.cancel();
        _timer = null;
      }
    });
  }

  @override
  void initState() {
    super.initState();
    _arm();
  }

  @override
  void didUpdateWidget(_Countdown old) {
    super.didUpdateWidget(old);
    if (old.until != widget.until) _arm();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _left);
}
