import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import 'publication_binding_dialog.dart';
import 'publication_controller.dart';

String publicationMessage(AppLocalizations l, String? issue) => switch (issue) {
  'unauthorized' || 'forbidden' => l.publicationAuthorizeHelp,
  'missing' => l.publicationMissing,
  'conflict' || 'readback' => l.publicationConflict,
  'accountChanged' => l.publicationAccountChanged,
  'relink' => l.publicationRelink,
  'linkUnavailable' => l.publicationLinkUnavailable,
  'network' || 'unavailable' || 'rateLimited' => l.publicationNetwork,
  'changed' => l.publicationWaiting,
  _ => l.publicationFailed,
};

/// An issue of the Google account, its access or Drive itself: every client
/// fails with it alike, so it is said once for the list, not on each client.
bool publicationIssueShared(String? issue) => const {
  'unauthorized',
  'forbidden',
  'accountChanged',
  'network',
  'unavailable',
  'rateLimited',
}.contains(issue);

/// Asks, then moves publication to the signed-in Google account
/// ([PublicationController.adoptAccount]).
Future<void> adoptPublicationAccount(
  BuildContext context,
  PublicationController controller,
) async {
  final l = AppLocalizations.of(context);
  if (await confirmAppAction(
    context,
    title: l.publicationAdoptTitle,
    message: l.publicationAdoptMessage,
    confirmLabel: l.publicationAdopt,
    cancelLabel: l.sshCancel,
    confirmKey: const ValueKey('publication-adopt-confirm'),
  )) {
    await controller.adoptAccount();
  }
}

/// The action that moves publication to the signed-in account, shown
/// while it is set up for another one.
class PublicationAdoptButton extends StatelessWidget {
  const PublicationAdoptButton({required this.controller, super.key});
  final PublicationController controller;
  @override
  Widget build(BuildContext context) => FilledButton.tonal(
    key: const ValueKey('publication-adopt'),
    onPressed: controller.editing
        ? null
        : () => adoptPublicationAccount(context, controller),
    child: Text(AppLocalizations.of(context).publicationAdopt),
  );
}

class PublicationSettingsPanel extends StatefulWidget {
  const PublicationSettingsPanel({
    required this.controller,
    this.showTitle = true,
    this.configuration = false,
    super.key,
  });
  final bool showTitle, configuration;
  final PublicationController controller;
  @override
  State<PublicationSettingsPanel> createState() => _PublicationSettingsState();
}

class _PublicationSettingsState extends State<PublicationSettingsPanel> {
  static const access = PublicationController.defaultAccess;
  List<PublicationFile>? folders;
  PublicationFile? folder;
  bool loading = false;
  String? folderError;

  @override
  void initState() {
    super.initState();
    // The folder may have been renamed in Drive itself.
    if (!widget.configuration) widget.controller.refreshFolderName();
  }

  Future<void> _rename(BuildContext context, PublicationController c) =>
      showDialog<void>(
        context: context,
        builder: (_) => _RenameFolderDialog(controller: c),
      );
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.controller,
    builder: (context, _) {
      final c = widget.controller,
          l = AppLocalizations.of(context),
          settings = c.settings;
      if (settings == null && !widget.configuration) {
        final setup = AppSpotlightTarget(
          id: 'publication-setup',
          child: ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(l.publicationTitle),
            subtitle: Text(l.publicationHelp),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => showDialog<void>(
              context: context,
              builder: (context) => AppFormDialog(
                title: Text(l.publicationTitle),
                content: PublicationSettingsPanel(
                  controller: c,
                  showTitle: false,
                  configuration: true,
                ),
                actions: [
                  AppSpotlightTarget(
                    id: 'publication-close',
                    child: TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(l.networkClose),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
        return widget.showTitle
            ? AppSettingsSection(title: l.uiClientProfiles, child: setup)
            : setup;
      }

      final needsAuthorization =
          c.needsAuthorization ||
          ['unauthorized', 'forbidden'].contains(folderError);
      // One primary action per state: while sign-in is the primary step,
      // enabling is tonal (UI-66).
      final enableStyle = needsAuthorization
          ? FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.secondaryContainer,
              foregroundColor: Theme.of(
                context,
              ).colorScheme.onSecondaryContainer,
            )
          : null;
      final content = Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (settings == null) Text(l.publicationHelp),
          if (needsAuthorization)
            AppSpotlightTarget(
              id: 'publication-authorize',
              child: FilledButton.icon(
                key: const ValueKey('publication-authorize'),
                onPressed: c.editing ? null : c.authorize,
                icon: const Icon(Icons.add_link),
                label: Text(l.publicationAuthorize),
              ),
            ),
          AppBusyLine(busy: c.editing, label: l.googleWorking),
          // An unauthorized error and the account error read the same:
          // one line (UI-51).
          for (final message in {
            if (c.accountError != null) l.publicationAuthorizeHelp,
            if (c.error != null) publicationMessage(l, c.error!.name),
          })
            AppNotice(message: message, error: true),
          if (c.accountMismatch && !needsAuthorization)
            AppNotice(
              key: const ValueKey('publication-account-mismatch'),
              message: l.publicationAccountChanged,
              error: true,
              action: PublicationAdoptButton(controller: c),
            ),
          if (settings == null && c.authorized) ...[
            Text(l.publicationLinkHelp),
            if (folders != null) ...[
              const SizedBox(height: 8),
              AppSelectField<String>(
                key: const ValueKey('publication-folder'),
                value: folder?.id ?? '',
                label: l.publicationFolder,
                options: [
                  ('', l.publicationNewFolder),
                  for (final f in folders!) (f.id, f.name),
                ],
                onChanged: c.editing
                    ? null
                    : (id) => setState(
                        () => folder = folders!
                            .where((f) => f.id == id)
                            .firstOrNull,
                      ),
              ),
              const SizedBox(height: 8),
            ],
            if (folders == null) Text(l.publicationNewFolder),
            if (folderError != null)
              AppNotice(
                message: publicationMessage(l, folderError),
                error: true,
              ),
            TextButton(
              onPressed: c.editing || loading
                  ? null
                  : () async {
                      setState(() => loading = true);
                      try {
                        final result = await c.folders();
                        if (mounted) {
                          setState(() {
                            folders = result;
                            folderError = null;
                          });
                        }
                      } on PublicationFailure catch (e) {
                        if (mounted) {
                          setState(() => folderError = e.issue.name);
                        }
                      } catch (_) {
                        if (mounted) setState(() => folderError = 'network');
                      } finally {
                        if (mounted) setState(() => loading = false);
                      }
                    },
              child: Text(l.publicationChooseFolder),
            ),
            AppSpotlightTarget(
              id: 'publication-configure',
              child: FilledButton(
                key: const ValueKey('publication-configure'),
                style: enableStyle,
                onPressed: c.editing
                    ? null
                    : () => c.configure(access, folder: folder),
                child: Text(l.publicationEnable),
              ),
            ),
          ],
          if (settings != null) ...[
            // The row is the folder itself; tapping renames it (Profiles A).
            ListTile(
              key: const ValueKey('publication-folder-row'),
              leading: const Icon(Icons.folder_outlined),
              title: Text(settings.folderName),
              subtitle: Text(l.publicationFolderRowHelp),
              onTap: c.editing ? null : () => _rename(context, c),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (c.openExternal != null && settings.folderReady)
                    IconButton(
                      key: const ValueKey('publication-open-drive'),
                      tooltip: l.publicationOpenDrive,
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () async {
                        final messenger = ScaffoldMessenger.maybeOf(context);
                        if (!await c.openFolder()) {
                          messenger?.showSnackBar(
                            SnackBar(content: Text(l.publicationOpenFailed)),
                          );
                        }
                      },
                    ),
                  IconButton(
                    key: const ValueKey('publication-rename'),
                    tooltip: l.publicationRename,
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: c.editing ? null : () => _rename(context, c),
                  ),
                ],
              ),
            ),
            if (!c.pickerReady)
              TextButton.icon(
                key: const ValueKey('publication-picker-settings'),
                onPressed: c.editing
                    ? null
                    : () => showDialog<void>(
                        context: context,
                        builder: (_) => _PickerSettingsDialog(controller: c),
                      ),
                icon: const Icon(Icons.folder_open),
                label: Text(l.publicationPickerSettings),
              ),
            const Divider(indent: 17, endIndent: 17),
            if (!settings.folderReady)
              FilledButton(
                onPressed: c.editing ? null : c.completeSetup,
                child: Text(l.publicationCompleteSetup),
              )
            else
              AppFormSwitch(
                title: l.publicationAuto,
                subtitle: l.uiPublicationAutoHelp,
                value: c.enabling ?? settings.enabled,
                onChanged: c.editing ? null : c.setEnabled,
              ),
            if (settings.access == PublicationAccess.link)
              Padding(
                padding: const EdgeInsets.only(top: 4, bottom: 12),
                child: AppFormHint(l.publicationLinkHelp),
              ),
            // Only a publication-wide failure belongs here; failed client
            // profiles are reported on the Clients page.
            if (c.error != null && !needsAuthorization)
              TextButton(
                onPressed: c.busy ? null : () => c.request(force: true),
                child: Text(l.publicationRetry),
              ),
          ],
        ],
      );
      return widget.showTitle
          ? AppSettingsSection(title: l.publicationTitle, child: content)
          : content;
    },
  );
}

/// Summary of the active clients whose profile publication failed, with one
/// retry for exactly those clients.
class UserPublicationView extends StatelessWidget {
  const UserPublicationView({
    required this.controller,
    required this.userId,
    super.key,
  });
  final PublicationController controller;
  final String userId;

  /// Sets publication up with the defaults, then publishes every client.
  Future<void> _setUp() async {
    if (await controller.setUpDefault()) controller.request(force: true);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    // Includes batch progress: this client's state changes inside a batch.
    listenable: controller.changes,
    builder: (context, _) {
      final l = AppLocalizations.of(context),
          queue = controller.queues[userId],
          result = controller.results[userId];
      if (controller.notConfigured) {
        final failure = controller.error;
        return AppNotice(
          key: ValueKey('publication-not-configured-$userId'),
          message: failure == null
              ? l.publicationNotConfigured
              : publicationMessage(l, failure.name),
          error: failure != null,
          margin: EdgeInsets.zero,
          action: controller.settingsEditing
              ? const AppBusyIcon(size: 24)
              : TextButton(
                  key: ValueKey('publication-set-up-$userId'),
                  onPressed: controller.editing ? null : _setUp,
                  child: Text(l.publicationEnable),
                ),
        );
      }
      if (controller.disabled) {
        return AppNotice(
          key: ValueKey('publication-disabled-$userId'),
          message: l.publicationDisabledNotice,
          margin: EdgeInsets.zero,
        );
      }
      if (controller.settings == null) return const SizedBox.shrink();
      // Set up under another account or Cloud project (a restored backup):
      // retrying cannot publish, only moving publication here can.
      if (controller.accountMismatch) {
        return AppNotice(
          key: ValueKey('publication-account-moved-$userId'),
          message: l.publicationAccountChanged,
          error: true,
          margin: EdgeInsets.zero,
          action: PublicationAdoptButton(controller: controller),
        );
      }
      final savedHash = controller.savedProfileHashFor(userId);
      final serverUnverified =
          controller.vpn.results[userId]?.hasBlockingErrors == true;
      final isUserBusy = controller.isUserBusy(userId);
      final published =
          !serverUnverified &&
          result != null &&
          result['hash'] == savedHash &&
          queue?['status'] != 'error';
      final issue = queue?['issue'] as String?;
      final working = !published && (controller.busy || isUserBusy);
      final isConflict =
          queue?['status'] == 'error' &&
          (issue == 'conflict' || issue == 'readback');
      final relink = queue?['status'] == 'error' && issue == 'relink';
      final user = controller.vpn.workspace.userById(userId);
      final content = Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Results are this device's own: after a pull it may have none
          // yet for a file another device published. That is a check, not a
          // rebinding.
          if (controller.bindingPending(userId))
            Text(
              result == null
                  ? l.publicationCheckPending
                  : l.publicationBindPending,
            ),
          if (!(serverUnverified && result != null) &&
              !published &&
              queue?['status'] == 'error') ...[
            AppNotice(
              message: publicationMessage(l, issue),
              error: true,
              margin: EdgeInsets.zero,
            ),
            AppBusyLine(busy: working, label: l.publicationWaiting),
          ] else
            AppBusyLine(
              busy: working,
              keepLabel: true,
              label: serverUnverified && result != null
                  ? l.publicationPreviousVerified
                  : published
                  ? l.publicationPublished
                  : l.publicationWaiting,
            ),
          if (!published) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                // Retrying cannot fix a missing binding: the person
                // rebinds the previous file or chooses a new link.
                if (relink && user != null) ...[
                  FilledButton.tonal(
                    key: ValueKey('publication-relink-$userId'),
                    onPressed: isUserBusy || controller.editing
                        ? null
                        : () => showDialog<void>(
                            context: context,
                            builder: (_) => PublicationBindingDialog(
                              controller: controller,
                              user: user,
                            ),
                          ),
                    child: Text(l.publicationRelinkAction),
                  ),
                  TextButton(
                    key: ValueKey('publication-new-link-$userId'),
                    onPressed: isUserBusy || controller.editing
                        ? null
                        : () async {
                            if (await confirmAppDanger(
                              context,
                              title: l.publicationNewLinkTitle,
                              message: l.publicationNewLinkMessage,
                              confirmLabel: l.publicationNewLink,
                              cancelLabel: l.sshCancel,
                              confirmKey: ValueKey(
                                'publication-new-link-confirm-$userId',
                              ),
                            )) {
                              await controller.createNewLink(userId);
                            }
                          },
                    child: Text(l.publicationNewLink),
                  ),
                ] else
                  TextButton(
                    key: ValueKey('publication-retry-$userId'),
                    onPressed: isUserBusy
                        ? null
                        : () => controller.request(
                            force: true,
                            targetUserId: userId,
                          ),
                    child: Text(l.runnerRetry),
                  ),
                if (isConflict)
                  FilledButton.tonal(
                    key: ValueKey('publication-force-overwrite-$userId'),
                    onPressed: isUserBusy
                        ? null
                        : () => controller.forceOverwrite(userId),
                    child: Text(l.publicationForceOverwrite),
                  ),
              ],
            ),
          ],
        ],
      );
      if (queue?['status'] == 'error') {
        return Card.filled(
          child: Padding(
            padding: const EdgeInsets.all(AppLayout.gap),
            child: content,
          ),
        );
      }
      return content;
    },
  );
}

class _PickerSettingsDialog extends StatefulWidget {
  const _PickerSettingsDialog({required this.controller});
  final PublicationController controller;
  @override
  State<_PickerSettingsDialog> createState() => _PickerSettingsDialogState();
}

class _PickerSettingsDialogState extends State<_PickerSettingsDialog> {
  late final apiKey = TextEditingController(
    text: widget.controller.pickerApiKey,
  );
  late final appId = TextEditingController(text: widget.controller.pickerAppId);
  bool busy = false, invalid = false;
  @override
  void dispose() {
    apiKey.dispose();
    appId.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PopScope(
      canPop: !busy,
      child: AppFormDialog(
        title: Text(l.publicationPickerSettings),
        content: SizedBox(
          width: 560,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(l.publicationPickerSetupHelp),
                TextField(
                  key: const ValueKey('picker-api-key'),
                  controller: apiKey,
                  enabled: !busy,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: l.publicationPickerApiKey,
                  ),
                ),
                TextField(
                  key: const ValueKey('picker-project-number'),
                  controller: appId,
                  enabled: !busy,
                  keyboardType: TextInputType.number,
                  decoration: InputDecoration(
                    labelText: l.publicationPickerProject,
                  ),
                ),
                if (invalid)
                  AppNotice(
                    message: l.publicationFailed,
                    error: true,
                    margin: const EdgeInsets.only(top: 12),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(l.runnerNotNow),
          ),
          FilledButton(
            key: const ValueKey('picker-settings-save'),
            onPressed: busy
                ? null
                : () async {
                    setState(() {
                      busy = true;
                      invalid = false;
                    });
                    try {
                      await widget.controller.configurePicker(
                        apiKey.text,
                        appId.text,
                      );
                      if (context.mounted) Navigator.pop(context);
                    } catch (_) {
                      if (mounted) setState(() => invalid = true);
                    } finally {
                      if (mounted) setState(() => busy = false);
                    }
                  },
            child: Text(l.vpnSave),
          ),
        ],
      ),
    );
  }
}

/// The folder's new name; it is renamed in Drive in place.
class _RenameFolderDialog extends StatefulWidget {
  const _RenameFolderDialog({required this.controller});
  final PublicationController controller;
  @override
  State<_RenameFolderDialog> createState() => _RenameFolderDialogState();
}

class _RenameFolderDialogState extends State<_RenameFolderDialog> {
  late final name = TextEditingController(
    text: widget.controller.settings?.folderName ?? '',
  );
  bool busy = false, invalid = false;
  String? failure;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final c = widget.controller, next = name.text.trim();
    if (!PublicationSettings.validFolderName(next)) {
      setState(() => invalid = true);
      return;
    }
    if (next == c.settings?.folderName) {
      Navigator.pop(context);
      return;
    }
    setState(() {
      busy = true;
      invalid = false;
      failure = null;
    });
    await c.renameFolder(next);
    if (!mounted) return;
    if (c.error == null && c.settings?.folderName == next) {
      Navigator.pop(context);
    } else {
      setState(() {
        busy = false;
        failure = publicationMessage(
          AppLocalizations.of(context),
          c.error?.name,
        );
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context);
    return PopScope(
      canPop: !busy,
      child: AppFormDialog(
        title: Text(l.publicationRename),
        content: SizedBox(
          width: 480,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                key: const ValueKey('publication-folder-name'),
                controller: name,
                enabled: !busy,
                autofocus: true,
                maxLength: PublicationSettings.folderNameLimit,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => busy ? null : _save(),
                onChanged: (_) {
                  if (invalid) setState(() => invalid = false);
                },
                decoration: InputDecoration(
                  labelText: l.publicationFolderName,
                  helperText: l.publicationRenameHelp,
                  errorText: invalid ? l.publicationFolderNameInvalid : null,
                ),
              ),
              if (failure != null)
                AppNotice(
                  message: failure!,
                  error: true,
                  margin: const EdgeInsets.only(top: 12),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(l.backupCancel),
          ),
          FilledButton.icon(
            key: const ValueKey('publication-rename-save'),
            onPressed: busy ? null : _save,
            icon: busy ? const AppBusyIcon() : null,
            label: Text(l.vpnSave),
          ),
        ],
      ),
    );
  }
}
