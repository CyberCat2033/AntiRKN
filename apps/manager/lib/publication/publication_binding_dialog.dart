import 'package:tunhub_design_system/tunhub_design_system.dart';
import 'dart:convert';
import 'package:tunhub_domain/tunhub_domain.dart';
import 'package:flutter/material.dart';
import '../l10n/app_localizations.dart';
import 'publication_controller.dart';
import 'publication_panel.dart';

class PublicationBindingDialog extends StatefulWidget {
  const PublicationBindingDialog({
    required this.controller,
    required this.user,
    super.key,
  });
  final PublicationController controller;
  final VpnUser user;
  @override
  State<PublicationBindingDialog> createState() =>
      _PublicationBindingDialogState();
}

class _PublicationBindingDialogState extends State<PublicationBindingDialog> {
  final link = TextEditingController();
  PublicationBindingPreview? preview;
  bool busy = false, picking = false, binding = false;
  String? issue;
  @override
  void initState() {
    super.initState();
    final pending = widget.controller.bindings[widget.user.id];
    final result = widget.controller.results[widget.user.id];
    final current =
        (widget.controller.bindingPending(widget.user.id) ? pending : null) ??
        pending ??
        result;
    if (current != null && current['fileId'] is String) {
      link.text = targetText(
        PublicationTarget(
          current['fileId'] as String,
          resourceKey: current['resourceKey'] as String?,
        ),
      );
    }
  }

  @override
  void dispose() {
    link.dispose();
    super.dispose();
  }

  Future<PublicationBindingPreview?> inspect({bool pick = false}) async {
    setState(() {
      busy = true;
      picking = pick;
      issue = null;
      preview = null;
    });
    try {
      final target = pick
          ? await widget.controller.pickFile(suggested: _linkedFileId())
          : PublicationTarget.parse(link.text);
      if (target == null || !mounted) return null;
      // The picker is closed: Cancel and Back now stop the inspection.
      setState(() => picking = false);
      link.text = targetText(target);
      final value = await widget.controller.inspectFile(widget.user.id, target);
      if (mounted) setState(() => preview = value);
      return value;
    } on PublicationFailure catch (e) {
      if (mounted) setState(() => issue = e.issue.name);
      return null;
    } on GoogleAccountFailure {
      if (mounted) setState(() => issue = 'picker');
      return null;
    } catch (_) {
      if (mounted) setState(() => issue = 'invalid');
      return null;
    } finally {
      if (mounted) {
        setState(() {
          busy = false;
          picking = false;
        });
      }
    }
  }

  Future<void> submit() async {
    if (busy) return;
    var target = preview;
    if (target == null) {
      target = await inspect();
      if (!mounted || target == null) return;
    }
    setState(() {
      busy = binding = true;
      issue = null;
    });
    try {
      await widget.controller.bindFile(target);
      if (mounted) Navigator.pop(context);
    } on PublicationFailure catch (e) {
      if (mounted) {
        setState(() {
          issue = e.issue.name;
          preview = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          issue = 'conflict';
          preview = null;
        });
      }
    } finally {
      if (mounted) setState(() => busy = binding = false);
    }
  }

  /// The file in the link field (the client's previous file when the
  /// dialog opens): the picker shows only it, so access to it is granted
  /// with one choice. An empty field shows every file.
  String? _linkedFileId() {
    if (link.text.trim().isEmpty) return null;
    try {
      return PublicationTarget.parse(link.text).fileId;
    } on PublicationFailure {
      return null;
    }
  }

  String targetText(PublicationTarget target) => target.resourceKey == null
      ? target.fileId
      : Uri.https('drive.google.com', '/uc', {
          'id': target.fileId,
          'resourcekey': target.resourceKey!,
        }).toString();

  String excerpt(String value) =>
      value.length > 32000 ? '${value.substring(0, 32000)}\n…' : value;

  @override
  Widget build(BuildContext context) {
    final l = AppLocalizations.of(context),
        c = widget.controller,
        value = preview;
    return PopScope(
      // Closing never traps the person: it stops waiting for the inspection,
      // the picker or the upload that follows a stored binding.
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop || !busy) return;
        if (picking) {
          c.picker?.cancel();
        } else {
          c.cancelBinding();
        }
      },
      child: AppFormDialog(
        title: Text(l.publicationBindTitle),
        content: SizedBox(
          width: 620,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(widget.user.name),
              Text(l.publicationBindHelp),
              const SizedBox(height: 12),
              TextField(
                key: const ValueKey('publication-file-link'),
                controller: link,
                enabled: !busy,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(labelText: l.publicationFileLink),
                onSubmitted: busy ? null : (_) => submit(),
                onChanged: (_) => setState(() {
                  preview = null;
                  issue = null;
                }),
              ),
              Wrap(
                spacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: busy ? null : inspect,
                    icon: busy && !picking && !binding
                        ? const AppBusyIcon()
                        : null,
                    label: Text(l.publicationInspect),
                  ),
                  TextButton.icon(
                    key: const ValueKey('publication-pick-file'),
                    onPressed: busy || !c.pickerReady
                        ? null
                        : () => inspect(pick: true),
                    icon: const Icon(Icons.folder_open),
                    label: Text(l.publicationPickFile),
                  ),
                ],
              ),
              if (!c.pickerReady) Text(l.publicationPickerSetupHelp),
              AppBusyLine(busy: picking, label: l.publicationPickerWaiting),
              if (issue != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    ['missing', 'forbidden', 'unauthorized'].contains(issue)
                        ? l.publicationFileAccessHelp
                        : issue == 'picker'
                        ? l.publicationPickerSetupHelp
                        : issue == 'invalid'
                        ? l.publicationBindInvalid
                        : publicationMessage(l, issue),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
              if (value != null) ...[
                const Divider(),
                Text(
                  value.file.name,
                  style: Theme.of(context).textTheme.titleMedium,
                ),
                SelectableText(value.file.id),
                Text(l.publicationBindReplace),
                Text(
                  c.settings?.access == PublicationAccess.link
                      ? l.publicationLinkHelp
                      : l.publicationPrivateHelp,
                ),
                AppExpansionTile(
                  key: const PageStorageKey('binding-old-preview'),
                  title: Text(l.publicationOldContent),
                  children: [SelectableText(excerpt(value.content))],
                ),
                if (value.draft case final draft?)
                  AppExpansionTile(
                    key: const PageStorageKey('binding-new-preview'),
                    title: Text(l.publicationNewContent),
                    children: [
                      SelectableText(excerpt(utf8.decode(draft.bytes))),
                    ],
                  )
                else
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      l.vpnLastProfile,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.primary,
                      ),
                    ),
                  ),
              ],
            ],
          ),
        ),
        actions: [
          TextButton(
            key: const ValueKey('publication-bind-cancel'),
            onPressed: picking
                ? () => c.picker?.cancel()
                : () => Navigator.pop(context),
            child: Text(l.sshCancel),
          ),
          FilledButton.icon(
            key: const ValueKey('publication-bind-confirm'),
            onPressed: busy || (value == null && link.text.trim().isEmpty)
                ? null
                : submit,
            icon: binding ? const AppBusyIcon() : null,
            label: Text(l.publicationBindConfirm),
          ),
        ],
      ),
    );
  }
}
