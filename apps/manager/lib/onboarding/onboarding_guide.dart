import 'package:antirkn_design_system/antirkn_design_system.dart';
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import 'onboarding_controller.dart';

/// What the guide needs to know about the workspace to point at the right
/// control: an empty catalog shows where to add, a filled one where to open.
typedef OnboardingFacts = ({
  bool hasServers,
  bool hasClients,
  bool hasProtocols,
});

/// One step: the page it shows, the control it highlights and its text.
typedef OnboardingStep = ({String target, String title, String message});

OnboardingStep onboardingStep(
  AppLocalizations l,
  int step,
  OnboardingFacts facts,
) => switch (step) {
  0 when facts.hasServers => (
    target: OnboardingTargets.firstServer,
    title: l.onboardingOpenServerTitle,
    message: l.onboardingOpenServerBody,
  ),
  0 => (
    target: OnboardingTargets.addServer,
    title: l.onboardingAddServerTitle,
    message: l.onboardingAddServerBody,
  ),
  1 when facts.hasClients => (
    target: OnboardingTargets.firstClient,
    title: l.onboardingOpenClientTitle,
    message: l.onboardingOpenClientBody,
  ),
  1 => (
    target: OnboardingTargets.addClient,
    title: l.onboardingAddClientTitle,
    message: facts.hasProtocols
        ? l.onboardingAddClientBody
        : l.onboardingNoProtocolBody,
  ),
  _ => (
    target: OnboardingTargets.backup,
    title: facts.hasServers
        ? l.onboardingBackupTitle
        : l.onboardingRestoreTitle,
    message: facts.hasServers
        ? l.onboardingBackupBody
        : l.onboardingRestoreBody,
  ),
};

/// The guide over [child]: the first-launch offer and the highlighted steps.
/// [onShowStep] opens the page of a step (step N is navigation destination
/// N); [onRestore], when given, offers the regular backup restore instead.
class OnboardingGuide extends StatelessWidget {
  const OnboardingGuide({
    required this.controller,
    required this.facts,
    required this.onShowStep,
    required this.child,
    this.onRestore,
    this.dependencies = const [],
    this.motion = MotionPreference.system,
    super.key,
  });
  final OnboardingController controller;
  final OnboardingFacts Function() facts;
  final ValueChanged<int> onShowStep;
  final VoidCallback? onRestore;

  /// Whatever [facts] reads: the step follows the workspace as it changes.
  final List<Listenable?> dependencies;
  final MotionPreference motion;
  final Widget child;

  void _show(int step) {
    onShowStep(step);
    controller.show(step);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, ...dependencies]),
    child: child,
    builder: (context, child) {
      final l = AppLocalizations.of(context);
      final skip = OutlinedButton(
        key: const ValueKey('onboarding-skip'),
        onPressed: () => controller.close(OnboardingOutcome.skipped),
        child: Text(l.onboardingSkip),
      );
      Widget? card;
      Object? target;
      switch (controller.phase) {
        case OnboardingPhase.hidden:
          break;
        case OnboardingPhase.invite:
          card = AppCoachCard(
            key: const ValueKey('onboarding-invite'),
            semanticsLabel: l.onboardingTitle,
            title: l.onboardingInviteTitle,
            message: l.onboardingInviteBody,
            actions: [
              if (onRestore case final restore?)
                TextButton(
                  key: const ValueKey('onboarding-restore'),
                  onPressed: restore,
                  child: Text(l.onboardingHaveBackup),
                ),
              skip,
              FilledButton(
                key: const ValueKey('onboarding-start'),
                autofocus: true,
                onPressed: () => _show(0),
                child: Text(l.onboardingShow),
              ),
            ],
          );
        case OnboardingPhase.tour:
          final index = controller.step;
          final step = onboardingStep(l, index, facts());
          target = step.target;
          card = AppCoachCard(
            key: ValueKey('onboarding-step-$index'),
            semanticsLabel: l.onboardingTitle,
            step: index,
            steps: OnboardingController.steps,
            progress: l.onboardingProgress(
              index + 1,
              OnboardingController.steps,
            ),
            title: step.title,
            message: step.message,
            actions: [
              if (index > 0)
                TextButton(
                  key: const ValueKey('onboarding-previous'),
                  onPressed: () => _show(index - 1),
                  child: Text(l.uiBack),
                ),
              skip,
              FilledButton(
                key: const ValueKey('onboarding-next'),
                autofocus: true,
                onPressed: controller.last
                    ? () => controller.close(OnboardingOutcome.done)
                    : () => _show(index + 1),
                child: Text(
                  controller.last ? l.onboardingDone : l.onboardingNext,
                ),
              ),
            ],
          );
      }
      return AppSpotlight(
        card: card,
        target: target,
        motion: motion,
        onTargetUsed: () => controller.close(OnboardingOutcome.done),
        onTargetLost: () => controller.close(OnboardingOutcome.skipped),
        onDismiss: () => controller.close(OnboardingOutcome.skipped),
        child: child!,
      );
    },
  );
}
