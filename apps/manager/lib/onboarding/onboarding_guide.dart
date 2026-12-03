import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:flutter/material.dart';

import '../app_strings.dart';
import '../l10n/app_localizations.dart';
import 'onboarding_controller.dart';
import 'onboarding_route.dart';

/// Turns the guide's state and the app's state into what the spotlight
/// shows: the offer, the current step or the paused note.
class OnboardingGuide {
  OnboardingGuide({
    required this.controller,
    required this.spotlight,
    required this.world,
    this.formChanges,
    this.filled,
    this.dockInset,
  });
  final OnboardingController controller;
  final AppSpotlightController spotlight;
  final GuideWorld Function() world;

  /// Text changes of the open form, for the Next button.
  final Listenable? Function()? formChanges;

  /// Whether a required field is filled; null leaves it to the field's
  /// own target, and unknown fields count as filled.
  final bool? Function(String field)? filled;

  /// Space for a bottom navigation bar under a docked note.
  final double Function(BuildContext context)? dockInset;

  static const _required = {
    GuideTargets.host,
    GuideTargets.user,
    GuideTargets.password,
    GuideTargets.key,
    GuideTargets.inboundTarget,
  };

  AppSpotlightRequest? request(BuildContext context) {
    final l = AppLocalizations.of(context);
    final inset = dockInset?.call(context) ?? 0;
    switch (controller.phase) {
      case OnboardingPhase.hidden:
        return null;
      case OnboardingPhase.invite:
        return AppSpotlightRequest(
          onDismiss: controller.close,
          card: AppCoachCard(
            key: const ValueKey('onboarding-invite'),
            semanticsLabel: l.onboardingTitle,
            icon: Icons.tour_outlined,
            title: l.onboardingInviteTitle,
            message: l.onboardingInviteBody,
            actions: [
              TextButton(
                key: const ValueKey('onboarding-later'),
                onPressed: controller.close,
                child: Text(l.onboardingLater),
              ),
              FilledButton(
                key: const ValueKey('onboarding-start'),
                autofocus: true,
                onPressed: controller.start,
                child: Text(l.onboardingShow),
              ),
            ],
          ),
        );
      case OnboardingPhase.paused:
        return AppSpotlightRequest(
          veil: false,
          focus: AppSpotlightFocus.keep,
          dockInset: inset,
          card: AppCoachCard(
            key: const ValueKey('onboarding-paused'),
            semanticsLabel: l.onboardingTitle,
            title: l.onboardingPausedTitle,
            message: l.onboardingPausedBody,
            onClose: controller.close,
            closeTooltip: l.onboardingClose,
            actions: [
              FilledButton.tonal(
                key: const ValueKey('onboarding-continue'),
                onPressed: controller.resume,
                child: Text(l.onboardingContinue),
              ),
            ],
          ),
        );
      case OnboardingPhase.tour:
        break;
    }
    final w = world();
    final step = resolveGuideStep(w, controller.progress);
    if (step.kind == GuideKind.field) controller.progress.field = step.target;
    controller.reached(step.phase, w.countsLoaded ? w.counts : null);
    final phases = w.phases;
    final stage = phases.indexOf(step.phase);
    final (title, body) = _text(l, step, w);
    // Skip first: the step's own action ends the rows, at the right.
    final actions = <Widget>[
      if (step.kind != GuideKind.done)
        TextButton(
          key: const ValueKey('onboarding-skip'),
          onPressed: () => controller.skipStage(step.phase, phases),
          child: Text(
            step.phase == GuidePhase.account
                ? l.onboardingWithoutAccount
                : l.onboardingSkipStage,
          ),
        ),
      if (step.previousField case final previous?)
        TextButton(
          key: const ValueKey('onboarding-previous'),
          onPressed: () => _point(previous),
          child: Text(l.uiBack),
        ),
      if (step.nextField case final next? when step.kind == GuideKind.field)
        _next(l, step, next),
      if (step.kind == GuideKind.done)
        FilledButton(
          key: const ValueKey('onboarding-done'),
          autofocus: true,
          onPressed: controller.finish,
          child: Text(l.onboardingDone),
        ),
    ];
    final card = AppCoachCard(
      key: ValueKey('onboarding-step-${step.id}'),
      semanticsLabel: l.onboardingTitle,
      step: stage,
      steps: phases.length,
      progress: l.onboardingStage(
        _phaseName(l, step.phase),
        stage + 1,
        phases.length,
      ),
      title: title,
      message: switch (step) {
        GuideStep(ban: final ban?) =>
          '${l.sshPossiblyBanned(wholeMinutes(ban))} $body',
        GuideStep(retry: true) => '${l.onboardingRetryHint} $body',
        _ => body,
      },
      onClose: step.kind == GuideKind.done ? null : controller.close,
      closeTooltip: l.onboardingClose,
      actions: actions,
    );
    final veiled = step.veiled;
    return AppSpotlightRequest(
      card: card,
      target: veiled ? step.target : null,
      veil: veiled,
      dockInset: inset,
      above: step.fields.isNotEmpty,
      reachable: {...step.fields, ...step.reachable},
      focus: switch (step.kind) {
        GuideKind.field || GuideKind.tap => AppSpotlightFocus.target,
        GuideKind.done => AppSpotlightFocus.card,
        GuideKind.decide ||
        GuideKind.wait ||
        GuideKind.note => AppSpotlightFocus.keep,
      },
      onDismiss: controller.pause,
    );
  }

  Widget _next(AppLocalizations l, GuideStep step, String next) {
    bool ready() =>
        !_required.contains(step.target) ||
        (filled?.call(step.target!) ?? spotlight.filled(step.target!) ?? true);
    Widget button() => FilledButton(
      key: const ValueKey('onboarding-next'),
      onPressed: ready() ? () => _point(next) : null,
      child: Text(l.onboardingNext),
    );
    final changes = formChanges?.call();
    return changes == null
        ? button()
        : ListenableBuilder(listenable: changes, builder: (_, _) => button());
  }

  /// Moves the guide to [field] and focus with it.
  void _point(String field) {
    controller.pointAt(field);
    spotlight.focusTarget(field);
  }

  static String _phaseName(AppLocalizations l, GuidePhase phase) =>
      switch (phase) {
        GuidePhase.account => l.onboardingPhaseAccount,
        GuidePhase.server => l.onboardingPhaseServer,
        GuidePhase.connection => l.onboardingPhaseConnection,
        GuidePhase.protocol => l.onboardingPhaseProtocol,
        GuidePhase.publication => l.onboardingPhasePublication,
        GuidePhase.client => l.onboardingPhaseClient,
      };

  static (String, String) _text(
    AppLocalizations l,
    GuideStep step,
    GuideWorld w,
  ) => switch (step.id) {
    'navigate' => (
      l.onboardingNavigateTitle(switch (step.destination) {
        0 => l.server,
        1 => l.vpnUsers,
        _ => l.settings,
      }),
      switch (step.phase) {
        GuidePhase.account => l.onboardingAccountBody,
        GuidePhase.publication => l.onboardingPublicationNavBody,
        _ => l.onboardingNavigateBody,
      },
    ),
    'accountNote' => (l.onboardingAccountTitle, l.onboardingAccountBody),
    'accountSync' => (
      l.onboardingAccountTitle,
      '${l.onboardingAccountSyncBody} ${l.onboardingAccountBody}',
    ),
    'accountRow' => (l.onboardingAccountTitle, l.onboardingAccountRowBody),
    'accountSignIn' => (
      l.onboardingAccountTitle,
      l.onboardingAccountSignInBody,
    ),
    'accountClose' => (
      l.onboardingAccountCloseTitle,
      l.onboardingAccountCloseBody,
    ),
    'accountWait' => (
      l.onboardingAccountWaitTitle,
      l.onboardingAccountWaitBody,
    ),
    'addServer' => (l.onboardingAddServerTitle, l.onboardingAddServerBody),
    'serverNote' => (l.onboardingAddServerTitle, l.onboardingServerNoteBody),
    GuideTargets.host => (l.onboardingHostTitle, l.onboardingHostBody),
    GuideTargets.port => (l.onboardingPortTitle, l.onboardingPortBody),
    GuideTargets.user => (l.onboardingUserTitle, l.onboardingUserBody),
    GuideTargets.auth => (l.onboardingAuthTitle, l.onboardingAuthBody),
    GuideTargets.password => (
      l.onboardingPasswordTitle,
      l.onboardingPasswordBody,
    ),
    GuideTargets.key => (l.onboardingKeyTitle, l.onboardingKeyBody),
    GuideTargets.connect => (l.onboardingConnectTitle, l.onboardingConnectBody),
    'openServer' => (l.onboardingOpenServerTitle, l.onboardingOpenServerBody),
    'trust' => (l.onboardingTrustTitle, l.onboardingTrustBody),
    'connecting' => (l.onboardingConnectingTitle, l.onboardingConnectingBody),
    'serverError' => (
      l.onboardingServerErrorTitle,
      l.onboardingServerErrorBody,
    ),
    'reconnect' => (l.onboardingReconnectTitle, l.onboardingReconnectBody),
    'privileges' => (l.onboardingPrivilegesTitle, l.onboardingPrivilegesBody),
    GuideTargets.sudo => (l.onboardingPrivilegesTitle, l.onboardingSudoBody),
    GuideTargets.sudoCheck => (
      l.onboardingSudoCheckTitle,
      l.onboardingSudoCheckBody,
    ),
    'preparing' => (l.onboardingPreparingTitle, l.onboardingPreparingBody),
    'installVless' => (
      l.onboardingInstallVlessTitle,
      l.onboardingInstallVlessBody,
    ),
    'install' => (l.onboardingInstallTitle, l.onboardingInstallBody),
    'installing' => (l.onboardingInstallingTitle, l.onboardingInstallingBody),
    'openVless' => (l.onboardingOpenVlessTitle, l.onboardingOpenVlessBody),
    'panelLoginOpen' => (
      l.onboardingPanelLoginTitle,
      l.onboardingPanelLoginOpenBody,
    ),
    'panelSigningIn' => (
      l.onboardingPanelSigningInTitle,
      l.onboardingConnectingBody,
    ),
    GuideTargets.panelUser => (
      l.onboardingPanelLoginTitle,
      l.onboardingPanelUserBody,
    ),
    GuideTargets.panelPassword => (
      l.onboardingPanelLoginTitle,
      l.onboardingPanelPasswordBody,
    ),
    GuideTargets.panelConnect => (
      l.onboardingPanelLoginTitle,
      l.onboardingPanelConnectBody,
    ),
    'inboundAdd' => (l.onboardingInboundAddTitle, l.onboardingInboundAddBody),
    'inboundFind' => (
      l.onboardingInboundTargetTitle,
      l.onboardingInboundFindBody,
    ),
    GuideTargets.inboundTarget => (
      l.onboardingInboundTargetTitle,
      l.onboardingInboundTargetBody,
    ),
    GuideTargets.inboundSave => (
      l.onboardingInboundSaveTitle,
      l.onboardingInboundSaveBody,
    ),
    'realityStart' => (
      l.onboardingRealityStartTitle,
      l.onboardingRealityStartBody,
    ),
    'realityHow' => (l.onboardingRealityHowTitle, l.onboardingRealityHowBody),
    'realitySearching' => (
      l.onboardingRealitySearchingTitle,
      l.onboardingRealitySearchingBody,
    ),
    'realityUse' => (l.onboardingRealityUseTitle, l.onboardingRealityUseBody),
    'applying' => (l.onboardingApplyingTitle, l.onboardingApplyingBody),
    'publicationNote' => (
      l.onboardingPublicationTitle,
      l.onboardingPublicationNavBody,
    ),
    'publicationOpen' => (
      l.onboardingPublicationTitle,
      l.onboardingPublicationOpenBody,
    ),
    'publicationSetup' => (
      l.onboardingPublicationTitle,
      l.onboardingPublicationSetupBody,
    ),
    'publicationClose' => (
      l.onboardingPublicationCloseTitle,
      l.onboardingPublicationCloseBody,
    ),
    'settingsBack' => (l.onboardingSettingsBackTitle, l.onboardingBackBody),
    'serverBack' => (l.onboardingServerBackTitle, l.onboardingBackBody),
    'serverListBack' => (l.onboardingServerListBackTitle, l.onboardingBackBody),
    'publicationAuthorize' => (
      l.onboardingPublicationAuthorizeTitle,
      l.onboardingPublicationAuthorizeBody,
    ),
    'publicationEnable' => (
      l.onboardingPublicationTitle,
      l.onboardingPublicationEnableBody,
    ),
    'addClient' => (l.onboardingAddClientTitle, l.onboardingAddClientBody),
    'clientNote' => (l.onboardingAddClientTitle, l.onboardingClientNoteBody),
    GuideTargets.clientName => (
      l.onboardingClientNameTitle,
      l.onboardingClientNameBody,
    ),
    GuideTargets.clientSave => (
      l.onboardingClientSaveTitle,
      l.onboardingClientSaveBody,
    ),
    'openClient' => (l.onboardingOpenClientTitle, l.onboardingOpenClientBody),
    'publishing' => (
      l.onboardingPublishingTitle,
      w.publicationAvailable
          ? l.onboardingPublishingBody
          : l.onboardingPublicationNavBody,
    ),
    'qr' => (l.onboardingQrTitle, l.onboardingQrBody),
    _ => (l.onboardingTitle, ''),
  };
}
