import 'package:flutter/material.dart';
import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:tunhub_domain/tunhub_domain.dart' show SettingsStore;
import 'package:tunhub_storage/tunhub_storage.dart' show openExternalUrl;

import '../l10n/app_localizations.dart';

/// The device setting that holds the accepted [disclaimerRevision].
const disclaimerSettingKey = 'disclaimerAccepted';

/// Raise when the text changes in substance: every device asks again.
const disclaimerRevision = '1';

final appPrivacyPolicy = Uri.parse(
  'https://github.com/CyberCat2033/TunHub/blob/master/PRIVACY.md',
);

/// Whether this device has yet to accept the current disclaimer.
Future<bool> disclaimerPending(SettingsStore settings) async =>
    await settings.readSetting(disclaimerSettingKey) != disclaimerRevision;

/// The disclaimer's sections, as `DISCLAIMER.md` and a summary of
/// `PRIVACY.md` word them.
List<Widget> disclaimerSections(AppLocalizations l) => [
  AppDocumentSection(
    title: l.disclaimerPurposeTitle,
    body: l.disclaimerPurpose,
  ),
  AppDocumentSection(title: l.disclaimerNotTitle, body: l.disclaimerNot),
  AppDocumentSection(
    title: l.disclaimerResponsibilityTitle,
    body: l.disclaimerResponsibility,
  ),
  AppDocumentSection(
    title: l.disclaimerWarrantyTitle,
    body: l.disclaimerWarranty,
  ),
  AppDocumentSection(
    title: l.disclaimerThirdPartyTitle,
    body: l.disclaimerThirdParty,
  ),
  Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      AppDocumentSection(
        title: l.disclaimerPrivacyTitle,
        body: l.disclaimerPrivacy,
      ),
      const SizedBox(height: AppLayout.smallGap),
      TextButton.icon(
        key: const ValueKey('disclaimer-privacy'),
        onPressed: () => openExternalUrl(appPrivacyPolicy),
        icon: Icon(Icons.open_in_new, semanticLabel: l.aboutOpensBrowser),
        label: Text(l.disclaimerPrivacyLink),
      ),
    ],
  ),
  AppDocumentSection(
    title: l.disclaimerConsentTitle,
    body: l.disclaimerConsent,
  ),
];

/// The first-launch disclaimer: read to the end, check, accept.
class DisclaimerPage extends StatelessWidget {
  const DisclaimerPage({
    required this.onAccept,
    required this.onDecline,
    super.key,
  });
  final Future<void> Function() onAccept;
  final VoidCallback onDecline;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return AppAgreementPage(
      key: const ValueKey('disclaimer'),
      title: l.disclaimerTitle,
      intro: l.disclaimerIntro,
      readHint: l.disclaimerReadHint,
      acknowledgement: l.disclaimerAcknowledge,
      acceptLabel: l.disclaimerAccept,
      declineLabel: l.disclaimerDecline,
      onAccept: onAccept,
      onDecline: onDecline,
      children: disclaimerSections(l),
    );
  }
}

/// Shows the disclaimer in [frame] until it is accepted, then [child]. The
/// app is not built before that, so nothing of it starts (no release checks,
/// no sync) until the user agreed.
class DisclaimerGate extends StatefulWidget {
  const DisclaimerGate({
    required this.settings,
    required this.frame,
    required this.onDecline,
    required this.child,
    super.key,
  });
  final SettingsStore settings;

  /// The themed, localized app around the disclaimer page.
  final Widget Function(Widget home) frame;
  final VoidCallback onDecline;
  final Widget child;

  @override
  State<DisclaimerGate> createState() => _DisclaimerGateState();
}

class _DisclaimerGateState extends State<DisclaimerGate> {
  bool _accepted = false;

  /// An unsaved acceptance still opens the app; the next launch asks again.
  Future<void> _accept() async {
    try {
      await widget.settings.writeSetting(
        disclaimerSettingKey,
        disclaimerRevision,
      );
    } catch (_) {}
    if (mounted) setState(() => _accepted = true);
  }

  @override
  Widget build(BuildContext context) => _accepted
      ? widget.child
      : widget.frame(
          DisclaimerPage(onAccept: _accept, onDecline: widget.onDecline),
        );
}
