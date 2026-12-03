// ignore: unused_import
import 'package:intl/intl.dart' as intl;
import 'app_localizations.dart';

// ignore_for_file: type=lint

/// The translations for English (`en`).
class AppLocalizationsEn extends AppLocalizations {
  AppLocalizationsEn([String locale = 'en']) : super(locale);

  @override
  String get appName => 'TunHub';

  @override
  String get overview => 'Overview';

  @override
  String get templateReady => 'Base configuration loaded.';

  @override
  String get templateLoading => 'Reading the base configuration…';

  @override
  String get profileWarning => 'Warning';

  @override
  String get profileError => 'Error';

  @override
  String get operationObserving =>
      'Another of your devices is applying changes here. The status updates automatically.';

  @override
  String get operationMissing =>
      'The server has not reported this operation. Check its status before continuing here.';

  @override
  String get operationTakeOver => 'Check and continue on this device';

  @override
  String get settings => 'Settings';

  @override
  String get prototype => 'P0 prototype';

  @override
  String get intro => 'Check which nodes are selected by your template groups.';

  @override
  String get source => 'Base configuration';

  @override
  String get sourceHelp =>
      'Choose a .yml or .yaml file for client profiles. The app saves its own copy; the source file is not modified.';

  @override
  String get preview => 'Preview group members';

  @override
  String get pending => 'Checking…';

  @override
  String get stale => 'Preview is out of date — run the check';

  @override
  String get nodes => 'Preview nodes';

  @override
  String get sampleNotice =>
      'These are sample node names without credentials. Server connections and publishing are not available here yet.';

  @override
  String get mixed => 'VLESS + TrustTunnel + AWG';

  @override
  String get noRuWg => 'Without RU and WG';

  @override
  String get nodeName => 'Node name';

  @override
  String get add => 'Add to preview';

  @override
  String get remove => 'Remove from preview';

  @override
  String get groups => 'Selected group members';

  @override
  String get diagnostics => 'Template diagnostics';

  @override
  String get noIssues => 'No structural issues found';

  @override
  String get noMembers => 'No nodes selected';

  @override
  String get incomplete => 'Additional verification is required';

  @override
  String get connectionNotRun => 'Network connection has not been tested';

  @override
  String get overviewText =>
      'Manage servers and VPN clients, generate personal Mihomo profiles, and sync your workspace through Google Drive. Choose the base configuration in Settings.';

  @override
  String get scope =>
      'Ubuntu • x86_64\nWindows • Linux • Android\nVLESS / TrustTunnel / AmneziaWG → Mihomo';

  @override
  String get theme => 'Theme';

  @override
  String get system => 'System';

  @override
  String get light => 'Light';

  @override
  String get dark => 'Dark';

  @override
  String get motion => 'Animations';

  @override
  String get reduced => 'Reduced';

  @override
  String get off => 'Off';

  @override
  String get motionHelp =>
      'System animation restrictions take priority. Your preference is saved on this device.';

  @override
  String get invalidName => 'Enter a unique, non-empty name';

  @override
  String get loadError => 'Could not load the base template';

  @override
  String get unexpectedError =>
      'Could not check the template. You can try again.';

  @override
  String get language => 'Interface language';

  @override
  String get languageSystem => 'Follow system';

  @override
  String get languageRussian => 'Русский';

  @override
  String get languageEnglish => 'English';

  @override
  String get languageHelp =>
      'Your choice is saved on this device. Other system languages use English.';

  @override
  String get localeSaveError =>
      'Could not save the language preference. Please try again.';

  @override
  String get localeLoadError =>
      'Could not read the language preference. Following the system language.';

  @override
  String fallback(String value) {
    return 'Core behavior for an empty group: $value';
  }

  @override
  String unknownDiagnostic(String code) {
    return 'Template settings need review ($code).';
  }

  @override
  String get diagnosticEmptyGroupRequiresPolicy =>
      'The group is empty. Mihomo will use its empty-group behavior; review the routing if needed.';

  @override
  String get diagnosticChainHasExtraNodes =>
      'Proxy_Chain contains nodes excluded from RemoteBalancer.';

  @override
  String get diagnosticUnreferencedGroup =>
      'Other groups and rules do not reference WG_Auto.';

  @override
  String get diagnosticBaseContainsProxies =>
      'Proxies from the base configuration are preserved and included in client profiles.';

  @override
  String get diagnosticInvalidYaml => 'Invalid YAML syntax or a duplicate key.';

  @override
  String get diagnosticTemplateSizeLimit => 'The template exceeds 256 KiB.';

  @override
  String get diagnosticTemplateDepthLimit => 'YAML nesting exceeds 32 levels.';

  @override
  String get diagnosticTemplateNodeLimit =>
      'The template contains too many elements.';

  @override
  String get diagnosticYamlAliasNotSupported =>
      'YAML aliases are not supported yet.';

  @override
  String get diagnosticYamlExplicitTagNotSupported =>
      'Explicit YAML tags are not supported yet.';

  @override
  String get diagnosticMultipleYamlDocuments =>
      'Expected a single YAML document.';

  @override
  String get diagnosticUnsupportedFilterPreview =>
      'This regular expression cannot be previewed precisely yet.';

  @override
  String get diagnosticProviderSnapshotRequired =>
      'A proxy-provider snapshot is needed to resolve the members.';

  @override
  String get diagnosticUnknownProxyReference =>
      'The group references an unknown node or group.';

  @override
  String get diagnosticServiceModeGroupEmpty =>
      'The group lists only nodes of servers in service mode and would be empty. The previous profile stays published; add another node to the group or bring a server back.';

  @override
  String get diagnosticUnknownRuleTarget =>
      'The rule references an unknown node or group.';

  @override
  String get diagnosticUnknownRuleProvider =>
      'A rule or DNS setting references an unknown rule-provider.';

  @override
  String get diagnosticGroupCycle => 'A cycle was found between proxy groups.';

  @override
  String get diagnosticDuplicateProxyName =>
      'Node and group names must be unique.';

  @override
  String get diagnosticInvalidEmptyFallback => 'Invalid empty-fallback value.';

  @override
  String get diagnosticUnsupportedRulePreview =>
      'This rule type still requires core validation.';

  @override
  String get selectTemplate => 'Choose YAML file';

  @override
  String importedTemplate(String name) {
    return 'Imported: $name';
  }

  @override
  String get templateReadError =>
      'Could not read the YAML file. The current template was kept.';

  @override
  String get server => 'Servers';

  @override
  String get networkTitle => 'Server addresses';

  @override
  String get networkSampleNotice =>
      'Sample data for one VPS. No SSH connection is made and no server settings are changed.';

  @override
  String get networkLoadSample => 'Load sample inventory';

  @override
  String get networkReloadSample => 'Reload sample inventory';

  @override
  String get networkLoading => 'Loading inventory…';

  @override
  String get networkLoadError =>
      'Could not read the inventory. The previous inventory and your choices are kept.';

  @override
  String get networkEmpty => 'No assigned addresses were found.';

  @override
  String get networkNotLoaded =>
      'Load the sample to explore address selection.';

  @override
  String get networkListener => 'Service listening address';

  @override
  String get networkEndpoint => 'Client connection address';

  @override
  String get networkListenerHelp =>
      'Choose an assigned IP or all interfaces. Protocol support and port conflicts must be checked before applying settings.';

  @override
  String get networkEndpointHelp =>
      'Public, stable addresses are suggested. With NAT, the client address can differ from the listening address.';

  @override
  String get networkChoose => 'Choose an address';

  @override
  String get networkClear => 'Clear selection';

  @override
  String get networkClose => 'Close';

  @override
  String get networkNoCandidates =>
      'There are no suitable addresses for this role.';

  @override
  String get networkWildcard => 'All interfaces';

  @override
  String get networkAssigned => 'Assigned on interface';

  @override
  String get networkSampleSource => 'Source: sample iproute2 data';

  @override
  String get networkObservedSource => 'Source: iproute2 observation';

  @override
  String get networkNotVerified =>
      'External TCP/UDP reachability has not been checked. Selecting an address does not apply any settings.';

  @override
  String networkObservedAt(String value) {
    return 'Inventory loaded: $value';
  }

  @override
  String networkSshPeer(String value) {
    return 'SSH transport address (separate): $value';
  }

  @override
  String networkSummary(int addresses, int routes, int rules) {
    return '$addresses unique IPs · $routes routes · $rules policy rules';
  }

  @override
  String get networkAssignments => 'Assigned addresses and status';

  @override
  String get networkSelectedUnavailable =>
      'Your previous choice is no longer usable. Choose an address again.';

  @override
  String get networkCategoryPublic => 'Public unicast';

  @override
  String get networkCategoryPrivate => 'Private';

  @override
  String get networkCategoryLoopback => 'Loopback';

  @override
  String get networkCategoryLinkLocal => 'Link-local';

  @override
  String get networkCategoryShared => 'Shared / CGNAT';

  @override
  String get networkCategoryDocumentation => 'Documentation range';

  @override
  String get networkCategoryMulticast => 'Multicast';

  @override
  String get networkCategoryUnspecified => 'Unspecified';

  @override
  String get networkCategorySpecial => 'Special-purpose range';

  @override
  String get networkHealthReady => 'Ready for selection';

  @override
  String get networkIssueDown => 'Interface is down';

  @override
  String get networkIssueUnknown => 'State or lifetime is unknown';

  @override
  String get networkIssueTentative => 'Address validation is pending';

  @override
  String get networkIssueDadfailed => 'Duplicate address detection failed';

  @override
  String get networkIssueExpired => 'Address has expired';

  @override
  String get networkIssueDeprecated => 'Address is deprecated';

  @override
  String get networkIssueTemporary => 'Temporary address';

  @override
  String get networkIssueNotPublic =>
      'Not suggested as a public client address';

  @override
  String get networkIssueUnsupported =>
      'Special address is not available for this role';

  @override
  String get networkIssueTunnel => 'Tunnel interface';

  @override
  String get networkIssueScope =>
      'Requires protocol support for an interface zone';

  @override
  String get networkIssueUnavailable => 'Address is no longer assigned';

  @override
  String get networkIssueStale =>
      'Observation time is in the future; refresh the inventory';

  @override
  String get networkSecondary => 'Secondary address';

  @override
  String networkPrefix(int value) {
    return 'Prefix: /$value';
  }

  @override
  String networkLifetime(String valid, String preferred) {
    return 'Valid / preferred lifetime: $valid / $preferred';
  }

  @override
  String get networkForever => 'Unlimited';

  @override
  String get networkUnknown => 'Unknown';

  @override
  String networkSeconds(int value) {
    return '$value s';
  }

  @override
  String get networkScopeGlobal => 'Global scope';

  @override
  String get networkScopeLink => 'Link scope';

  @override
  String get networkScopeHost => 'Host scope';

  @override
  String get networkScopeSite => 'Site scope';

  @override
  String get networkScopeOther => 'Other scope';

  @override
  String get networkInterfaceUp => 'Interface is up';

  @override
  String get networkInterfaceStateUnknown => 'Operational state is unknown';

  @override
  String get sshServerName => 'Server name (optional)';

  @override
  String get sshEdit => 'Edit connection';

  @override
  String get sshEditHelp =>
      'Saving will close the SSH session. Connect again to apply the changes.';

  @override
  String get sshOsUnknown => 'OS version will be read on connection';

  @override
  String get sshReplaceServer => 'This is a different server';

  @override
  String get sshReplaceServerHelp =>
      'Continue only if you intentionally replaced the server or changed its address. Verify the new fingerprint through its VPS console. Confirming will replace the saved trusted key; rejecting keeps the old key. Your login details are retained.';

  @override
  String get sshHost => 'Server address';

  @override
  String get sshPort => 'SSH port';

  @override
  String get sshUser => 'SSH user';

  @override
  String get sshPassword => 'SSH password';

  @override
  String get sshAuthPassword => 'Password';

  @override
  String get sshAuthKey => 'Private key';

  @override
  String get sshAuthAgent => 'Linux SSH-agent';

  @override
  String get sshAgentHelp =>
      'Use keys loaded in the local SSH-agent. The private key stays with the agent.';

  @override
  String get sshPickKey => 'Choose private key';

  @override
  String get sshKeyHelp =>
      'Choose the private file, for example id_ed25519, without .pub. An independent copy is saved in the encrypted vault.';

  @override
  String get sshNoKey => 'No private key selected';

  @override
  String get sshPassphrase => 'Key passphrase (if encrypted)';

  @override
  String get sshSave => 'Save connection';

  @override
  String get sshConnect => 'Connect';

  @override
  String get sshSaveAndConnect => 'Save and connect';

  @override
  String get sshDisconnect => 'Disconnect';

  @override
  String get sshCancel => 'Cancel';

  @override
  String get sshRefresh => 'Refresh from server';

  @override
  String get sshConnecting => 'Connecting…';

  @override
  String get sshReading => 'Reading server information…';

  @override
  String get sshConnected => 'Connected';

  @override
  String get sshIdle => 'Disconnected';

  @override
  String get sshTrustTitle => 'Verify server identity';

  @override
  String get sshTrustHelp =>
      'Compare this SHA-256 fingerprint with a trusted source, such as your VPS console. Accepting saves this server identity before authentication.';

  @override
  String get sshTrustAccept => 'Trust and continue';

  @override
  String get sshTrustReject => 'Reject';

  @override
  String get sshTrustedKey => 'Trusted server key';

  @override
  String get sshDelete => 'Delete saved connection';

  @override
  String get sshDeleteHelp =>
      'Delete this saved server and its credentials from this device? Nothing on the VPS will be changed.';

  @override
  String get sshInvalidSettings =>
      'Check the address, port, user and authentication details.';

  @override
  String get sshInvalidKey =>
      'Cannot read or decrypt this private key. Check its format and passphrase. A .pub file cannot be used for login.';

  @override
  String get sshAuthenticationError =>
      'Authentication failed. Check the user and credentials.';

  @override
  String get sshHostChanged =>
      'The server key differs from the trusted key. Connection blocked. Verify the change through your VPS console.';

  @override
  String get sshHostRejected => 'Server identity was not accepted.';

  @override
  String get sshNetworkError =>
      'Could not reach the SSH server or the connection was lost.';

  @override
  String get sshTimeout => 'The operation timed out. You can retry.';

  @override
  String get sshCancelled => 'Operation cancelled.';

  @override
  String get sshCommandError =>
      'The server could not provide complete information. The previous inventory is retained.';

  @override
  String get sshOutputLimit =>
      'Server output exceeded the allowed size. The previous inventory is retained.';

  @override
  String get sshInvalidInventory =>
      'The server returned an invalid inventory. The previous inventory is retained.';

  @override
  String get sshUnsupportedOs => 'This connection requires Ubuntu on x86_64.';

  @override
  String get sshDisconnected =>
      'SSH connection closed. Reconnect to refresh the inventory.';

  @override
  String get sshTrustSaveError =>
      'Could not save server trust. Authentication was stopped.';

  @override
  String get sshAgentError =>
      'Linux SSH-agent is unavailable or has no supported keys. Load your key into the agent or choose a private key file.';

  @override
  String get vaultPassword => 'Master password';

  @override
  String get vaultLocked =>
      'Connection data is unavailable. Reopen the server.';

  @override
  String get vaultRetry => 'Retry';

  @override
  String get vaultUnavailable => 'Unable to open saved connections. Retry.';

  @override
  String get vaultMissingKey =>
      'The device encryption key is unavailable. Saved data has been kept.';

  @override
  String get vaultDamaged =>
      'Incorrect master password or damaged storage. Saved data has been preserved.';

  @override
  String get vaultCorrupt =>
      'Storage is damaged or uses an unsupported format. Its file has been preserved.';

  @override
  String get vaultWriteFailed =>
      'Unable to save the connection. Previous data has been kept.';

  @override
  String get vaultBusy =>
      'This connection was changed in another app instance. Reopen it before editing.';

  @override
  String get vaultExists => 'Saved data already exists. Reopen the server.';

  @override
  String get vaultWeakPassword =>
      'Use matching passwords of 12 to 1024 characters.';

  @override
  String get networkExternal => 'External addresses';

  @override
  String get networkInternal => 'Internal addresses';

  @override
  String get networkExternalEmpty =>
      'No public addresses were found on the interfaces.';

  @override
  String get networkInternalEmpty => 'No internal addresses were found.';

  @override
  String get networkClassHint =>
      'External means public unicast; internal includes local and special ranges. This does not prove Internet reachability.';

  @override
  String get inventoryTitle => 'VPS software and resources';

  @override
  String get inventoryScope =>
      'Checks cover standard binary paths, systemd units and recognized images in local Docker. Custom paths, renamed images and rootless Docker may require a separate check. Detection does not confirm protocol compatibility.';

  @override
  String get inventoryStale => 'Data from the last connection.';

  @override
  String get inventoryDetected => 'Detected';

  @override
  String get inventoryAbsent => 'Not found in checked locations';

  @override
  String get inventoryUnknown => 'Could not determine presence';

  @override
  String get inventoryPartial => 'Some checks were incomplete';

  @override
  String get inventoryUnavailable => 'Unavailable on this system';

  @override
  String get inventoryDenied => 'Insufficient access';

  @override
  String get inventoryFailed => 'Could not check';

  @override
  String get inventoryTimeout => 'Check timed out';

  @override
  String get inventoryInvalid => 'Unrecognized response';

  @override
  String get inventoryOutputLimit => 'Response exceeded the limit';

  @override
  String get inventoryOk => 'Checked';

  @override
  String get inventoryVersionUnknown => 'Version unknown';

  @override
  String inventoryVersion(String value) {
    return 'Version: $value';
  }

  @override
  String get inventoryBinary => 'Program file';

  @override
  String get inventoryKernelModule => 'Loaded kernel module';

  @override
  String get inventoryRunning => 'Active';

  @override
  String get inventoryStopped => 'Inactive';

  @override
  String get inventoryServiceFailed => 'Failed';

  @override
  String get inventoryStateUnknown => 'Runtime state unknown';

  @override
  String get inventoryKernel => 'Kernel';

  @override
  String get inventoryInit => 'PID 1';

  @override
  String get inventoryCpu => 'Online CPUs';

  @override
  String get inventoryMemory => 'Total RAM';

  @override
  String get inventoryAvailableMemory => 'Available RAM';

  @override
  String get inventoryDisk => 'Free space on /';

  @override
  String get inventoryUid => 'Effective UID';

  @override
  String get inventoryTools => 'System tools';

  @override
  String get inventoryToolsEmpty => 'None of the checked tools were found';

  @override
  String get inventoryPrivilegesHint =>
      'UID and sudo availability describe the SSH account. Use the administrative access check to retry restricted reads.';

  @override
  String inventoryMiB(String value) {
    return '$value MiB';
  }

  @override
  String get inventoryPorts => 'Occupied ports';

  @override
  String get inventoryPortsHint =>
      'TCP listeners and bound UDP sockets in the SSH network namespace. External reachability, firewall and dual-stack conflicts are not tested.';

  @override
  String get inventoryNoPorts => 'No sockets were found';

  @override
  String get addServer => 'Add server';

  @override
  String get noServers => 'No servers yet';

  @override
  String get noServersHelp => 'Use + in the top right to add a server.';

  @override
  String get showPassword => 'Show password';

  @override
  String get hidePassword => 'Hide password';

  @override
  String get migrateConnection => 'Transfer saved connection';

  @override
  String get migrateConnectionHelp =>
      'Enter your old master password once to transfer the saved connection. It will open automatically afterwards.';

  @override
  String get databaseOpenError =>
      'Unable to open the local database. Your saved data has been kept.';

  @override
  String get settingsSaveError => 'Unable to save the setting. Try again.';

  @override
  String get draftSaveError =>
      'Template could not be saved on this device. Retry before closing the app.';

  @override
  String get draftSaving => 'Saving template…';

  @override
  String get draftSaved => 'Template saved on this device';

  @override
  String get sshJump => 'Jump SSH';

  @override
  String get sshDirect => 'Direct connection';

  @override
  String get sshJumpMissing => 'Server unavailable';

  @override
  String sshVia(String server) {
    return 'Via $server';
  }

  @override
  String get sshInvalidJump =>
      'The SSH route is invalid: a server is missing or the route contains a cycle. Edit the jump selection.';

  @override
  String get sshJumpHostChanged =>
      'The jump server’s SSH key has changed. Open that server and verify its new fingerprint before connecting.';

  @override
  String get privilegesTitle => 'Administrative access';

  @override
  String get privilegesUnknown =>
      'Administrative access has not been checked in this session.';

  @override
  String get privilegesRoot =>
      'Connected as root. No additional password is needed.';

  @override
  String get privilegesNoPassword =>
      'The sudo check succeeded without a password.';

  @override
  String get privilegesPassword => 'The sudo check succeeded with a password.';

  @override
  String get privilegesRequired =>
      'sudo requires a password. Enter it below and retry.';

  @override
  String get privilegesAuthentication =>
      'sudo rejected the password. Check it before retrying.';

  @override
  String get privilegesDenied =>
      'The server denied this sudo command. The account may lack permission.';

  @override
  String get privilegesUnavailable => 'sudo is not available on the server.';

  @override
  String get privilegesTerminal =>
      'The sudo policy requires an interactive terminal. This mode is not supported yet.';

  @override
  String get privilegesInvalidPassword =>
      'Use up to 1024 characters without line breaks or NUL.';

  @override
  String get privilegesCheck => 'Confirm password';

  @override
  String get privilegesChecking => 'Checking administrative access…';

  @override
  String get privilegesSudoPassword => 'Separate sudo password';

  @override
  String get privilegesSshPasswordHint =>
      'Leave empty to use the saved SSH password. A separate password is stored encrypted.';

  @override
  String get privilegesKeyPasswordHint =>
      'Enter the account password requested by sudo. The private key passphrase is not used. The password is stored encrypted.';

  @override
  String get privilegesScope =>
      'Enter the sudo password to continue. It will be saved encrypted on confirmation.';

  @override
  String get runnerTitle => 'Server jobs';

  @override
  String get runnerHelp =>
      'Installation and diagnostic jobs run on the server. Progress is retained after the app closes or SSH disconnects.';

  @override
  String get runnerPrepare => 'Set up server jobs';

  @override
  String get runnerStart => 'Run server check';

  @override
  String get runnerPlanTitle => 'Server change plan';

  @override
  String get runnerPlanBody =>
      'Install or repair the bundled executor; the known previous release will be upgraded while retaining the journal. Enable the systemd service at startup and create a private job directory. The executor needs network access and write access to /usr/local and /etc for approved installations. Requires Python 3.8+ with SQLite and systemd 235+. Package upgrades are not part of this plan.';

  @override
  String get runnerPlanRelease => 'Bundle SHA-256';

  @override
  String get runnerApply => 'Apply plan';

  @override
  String get runnerNotNow => 'Not now';

  @override
  String get runnerPending =>
      'The submission is saved locally; its server result needs checking.';

  @override
  String get runnerRetry => 'Check and retry this request';

  @override
  String get runnerReconnect => 'Reconnect runner';

  @override
  String get runnerResend => 'Send again';

  @override
  String get runnerConnectionLost =>
      'Connection lost. The server job may still be running. Reconnect to retrieve its result.';

  @override
  String get runnerNotRunning =>
      'The worker has not confirmed that it is running. Refresh its status or apply the setup plan.';

  @override
  String get runnerCancelRequested =>
      'Cancellation requested; waiting for a safe stopping point.';

  @override
  String get runnerCancel => 'Cancel server job';

  @override
  String get runnerResetQueue => 'Reset job queue';

  @override
  String get runnerResetQueueTitle => 'Reset the job queue?';

  @override
  String get runnerResetQueueHelp =>
      'All server jobs of this server are cancelled and the queue is cleared. Steps already applied on the server are not undone; check the server state afterwards.';

  @override
  String get runnerEventsTruncated =>
      'Older events have been rotated on the server. The current checkpoint is available.';

  @override
  String get runnerJournal => 'Job events';

  @override
  String get runnerHistory => 'Recent jobs';

  @override
  String get runnerPrerequisites =>
      'This runner requires Ubuntu x86_64, a running systemd 235+, and Python 3.8+ with SQLite. No changes were applied.';

  @override
  String get runnerConflict =>
      'The server state conflicts with this plan or request. Refresh the details before continuing.';

  @override
  String get runnerIncompatible =>
      'The installed runner version is incompatible with this build.';

  @override
  String runnerVersionDetails(String installed, String bundled) {
    return 'Installed: $installed · App: $bundled. Update the app or report these IDs.';
  }

  @override
  String get runnerInstallFailed =>
      'Setup could not be confirmed. Some changes may have been applied. Refresh the server state before retrying.';

  @override
  String get runnerInvalidResponse =>
      'The runner returned an invalid response. Check the saved result before retrying.';

  @override
  String get runnerUnavailable =>
      'The job service is unavailable. Check the SSH connection and administrative access.';

  @override
  String get runnerStorage =>
      'The local job journal could not be saved or restored. Check local storage before retrying.';

  @override
  String get runnerBusy =>
      'Another server job is active. Wait for it to finish.';

  @override
  String get runnerProbeBusy =>
      'A connection check is still running on this server. Try again in a few minutes.';

  @override
  String get runnerWaitingProbe =>
      'Waiting for a connection check on the server to finish…';

  @override
  String get runnerMissing => 'This request has not been found on the server.';

  @override
  String get runnerCapacity =>
      'The server job journal has reached its capacity.';

  @override
  String get runnerPlanned => 'Queued';

  @override
  String get runnerRunning => 'Running';

  @override
  String get runnerSucceeded => 'Completed';

  @override
  String get runnerCancelled => 'Cancelled';

  @override
  String get runnerFailed => 'Failed';

  @override
  String get runnerPartial => 'Partially applied';

  @override
  String get runnerAttention => 'Needs attention';

  @override
  String get runnerSample => 'Server check passed';

  @override
  String get runnerRecovered => 'Resumed from a saved checkpoint';

  @override
  String get runnerInboundReady => 'Inbounds answer connections';

  @override
  String get runnerInboundNotReady =>
      'Not every inbound is confirmed to accept clients yet: after a restart REALITY first probes its target, which takes a few seconds';

  @override
  String get runnerUpgradePreparing => 'Preparing upgrade...';

  @override
  String get runnerUpgradeDownloading => 'Downloading package...';

  @override
  String get runnerUpgradeBackingUp => 'Creating backup...';

  @override
  String get runnerUpgradeSyntaxChecking => 'Validating binary...';

  @override
  String get runnerUpgradeSwitching => 'Switching version...';

  @override
  String get runnerUpgradeVerifying =>
      'Checking the service and real connections (up to 1 min)…';

  @override
  String get runnerUpgradeRollingBack => 'Rolling back...';

  @override
  String get runnerUpgradeCompleted => 'Upgrade completed';

  @override
  String get runnerUpgradeRolledBack => 'Rolled back to previous version';

  @override
  String get runnerUpgradeSyntaxFailed => 'Binary validation failed';

  @override
  String get runnerUpgradeHealthcheckFailed =>
      'Health check failed (rolled back)';

  @override
  String get runnerUpgradeAwaitingConfirmation =>
      'Connections verified · confirming (automatic rollback in 5 minutes without confirmation)';

  @override
  String get runnerUpgradeConfirmed => 'Update confirmed';

  @override
  String get runnerUpgradeConnectivityFailed =>
      'Connections stopped working after the update — rolled back';

  @override
  String get runnerUpgradeChecksRequired =>
      'This update needs connection checks from the app: update the app and start the update again';

  @override
  String get runnerUpgradeChecksCoverage =>
      'The checks do not cover every enabled connection';

  @override
  String get runnerUpgradeChecksChanged =>
      'Connections or the device network changed during the check';

  @override
  String get runnerUpgradeChecksTimeout =>
      'Not enough time left for the connection checks';

  @override
  String get runnerUpgradeChecksFailed =>
      'Connections work worse after the update than before — returning the previous version';

  @override
  String get runnerUpgradeChecksPanelApi =>
      'After the update the app cannot work with 3x-ui';

  @override
  String get runnerUpgradeAwaitingChecks =>
      'Updated · checking connections from the device (rolled back without the checks)';

  @override
  String get upgradeChecksBaseline =>
      'Checking connections from this device before the update';

  @override
  String get upgradeChecksUpgrading => 'Updating on the server';

  @override
  String get upgradeChecksComparison =>
      'Checking the same connections after the update';

  @override
  String get upgradeChecksRollingBack => 'Returning the previous version';

  @override
  String get upgradeChecksCommitted => 'Updated: connections work as before';

  @override
  String get upgradeChecksRolledBack => 'The previous version is back';

  @override
  String get upgradeChecksFailed => 'The update did not finish';

  @override
  String get upgradeChecksUnavailable =>
      'Connection checks are not available on this device';

  @override
  String get upgradeChecksProblem => 'A connection did not pass the check';

  @override
  String get upgradeChecksStopTitle => 'Stop the update?';

  @override
  String get upgradeChecksStopHelp =>
      'An update already on the server is rolled back to the previous version. Connections are checked again.';

  @override
  String get runnerUpgradeDownloadMissing => 'Package asset not found (404)';

  @override
  String get runnerUpgradeDownloadFailed => 'Download failed';

  @override
  String get runnerUpgradeChecksumFailed => 'Checksum mismatch';

  @override
  String get runnerUpgradeConflict => 'Server state conflict';

  @override
  String get runnerUpgradeFailedGeneric => 'Upgrade failed';

  @override
  String get runnerUpgradeInProgressGeneric => 'Upgrading...';

  @override
  String get componentsInstall => 'Install components';

  @override
  String get componentsSelectionHelp =>
      'Install a missing panel and its Xray. TrustTunnel and AmneziaWG installers will follow.';

  @override
  String get componentsPort => 'Panel local port';

  @override
  String get componentsPortHelp => 'SSH access only; this is not a VPN port.';

  @override
  String get componentsPortInvalid => 'Enter a port between 1024 and 65535.';

  @override
  String get componentsPrepare => 'Prepare plan';

  @override
  String get componentsPlan => '3x-ui / Xray installation plan';

  @override
  String get componentsExisting =>
      'An existing installation was found or could not be ruled out. Automatic reinstallation is unavailable; its configuration is preserved.';

  @override
  String get componentsPrerequisites =>
      'Requires Ubuntu x86_64, Python 3.8+ with SQLite, systemd 235+, nsenter, ca-certificates and 600 MiB free space. Missing prerequisites need separate preparation.';

  @override
  String get componentsPortBusy =>
      'Panel port is occupied. Choose another port and prepare a new plan.';

  @override
  String get componentsPlanBody =>
      'The pinned archive will be downloaded and verified, then a new configuration and service with automatic startup will be created. Initial setup runs in an isolated network; the panel then listens only on 127.0.0.1. Credentials are created once and the subscription service is disabled.';

  @override
  String get componentsDependencies =>
      'The archive includes Xray and geodata. This plan does not update APT packages.';

  @override
  String get componentsRunnerDependency =>
      'The job runner will be installed, repaired or upgraded from the known previous release. It requires network access and write access to installation directories. Job history is retained.';

  @override
  String get componentsPanelAccess => 'Installed panel access';

  @override
  String get componentsAccessHelp =>
      'Credentials are stored encrypted. The address is reachable on the server through an SSH tunnel.';

  @override
  String get componentsPassword => 'Panel password';

  @override
  String componentsVerified(String time) {
    return 'API verified through SSH: $time';
  }

  @override
  String get componentsVerifyApi => 'Verify API through SSH';

  @override
  String get componentsJob => '3x-ui / Xray';

  @override
  String get componentsDownloaded => 'Archive downloaded and verified';

  @override
  String get componentsExtracted => 'Files installed';

  @override
  String get componentsConfigured =>
      'Private panel configured and credentials created';

  @override
  String get componentsStarted => 'Service started';

  @override
  String get componentsChecked =>
      'Versions, settings and API verified on the server';

  @override
  String get componentsDownloadFailed =>
      'Archive download failed. Installation is incomplete.';

  @override
  String get componentsChecksumFailed =>
      'Checksum mismatch. The archive will not be executed.';

  @override
  String get vpnRealityFingerprint =>
      'REALITY on current Xray accepts only Chrome, Firefox or Safari from Mihomo clients. With this fingerprint Clash Meta clients and the app\'s check cannot connect; choose one of them.';

  @override
  String get componentsArchiveInvalid =>
      'This release\'s archive does not contain the programs TunHub installs. Nothing was changed; choose another version.';

  @override
  String get componentsApiFailed =>
      'Panel operation could not be verified. Check the journal and service state.';

  @override
  String get componentsPartial =>
      'The operation stopped after applying some changes. Created files are retained; the installation has not been rolled back.';

  @override
  String get componentsResume => 'Resume installation';

  @override
  String get componentsResumePlan =>
      'The same job will resume from its saved step. Verified files are reused and credentials are retained. Resource ownership is checked before changes; a conflict stops the operation.';

  @override
  String get componentsDownloading => 'Downloading archive';

  @override
  String get componentsExtracting => 'Extracting and verifying files';

  @override
  String get componentsConfiguring => 'Configuring panel in isolated network';

  @override
  String get componentsStarting => 'Starting service';

  @override
  String get componentsChecking => 'Checking state and API';

  @override
  String get componentsBuilding => 'Building executables on server';

  @override
  String get componentsPlanSummary =>
      'Install the panel and Xray with automatic startup. Panel access is through SSH.';

  @override
  String get componentsRunnerSummary =>
      'The server job service will also be set up.';

  @override
  String get componentsDetails => 'Details';

  @override
  String get componentsEditPlan => 'Edit';

  @override
  String get vpnUsers => 'Clients';

  @override
  String get vpnUsersHelp =>
      'Create each client once. TunHub prepares personal access to every configured managed inbound on every server.';

  @override
  String get vpnAddUser => 'Add client';

  @override
  String get vpnDisabledClients => 'Disabled clients';

  @override
  String get vpnSortTooltip => 'Client order';

  @override
  String get vpnSortDate => 'Date added';

  @override
  String get vpnSortName => 'Name';

  @override
  String get vpnSortTraffic => 'Traffic this month';

  @override
  String get vpnSortAscending => 'Ascending';

  @override
  String get vpnSortDescending => 'Descending';

  @override
  String get vpnSyncForce => 'Check servers and all Drive files';

  @override
  String get vpnClientsMenu => 'More actions';

  @override
  String vpnTrafficFor(String month) {
    return 'Traffic for $month';
  }

  @override
  String uiClientsAccessVia(String protocols) {
    return 'Access via $protocols';
  }

  @override
  String get uiClientsNoAccessHelp =>
      'No server has a protocol for clients yet. Add or enable one on the Servers tab.';

  @override
  String get uiClientsNoAccessTitle => 'Clients have nowhere to connect yet';

  @override
  String get clientsSignInMessage =>
      'Profiles are ready but are not published to Drive.';

  @override
  String get clientsSyncTitle => 'Checking servers and publishing';

  @override
  String clientsSyncProgress(int done, int total) {
    return 'Profiles: $done of $total';
  }

  @override
  String get clientsShowFailed => 'Show';

  @override
  String get clientsOnlyFailed => 'Only with errors';

  @override
  String get clientsShowAll => 'Show all clients';

  @override
  String vpnAccessOn(String name) {
    return 'Access for “$name” is on';
  }

  @override
  String vpnAccessOff(String name) {
    return 'Access for “$name” is off';
  }

  @override
  String get uiUndo => 'Undo';

  @override
  String get clientsSearch => 'Search clients';

  @override
  String get clientsSearchClear => 'Clear search';

  @override
  String get clientsNotFound => 'No clients found';

  @override
  String get clientsHideCard => 'Hide the card';

  @override
  String get uiResizePanes => 'Drag to resize the panes';

  @override
  String clientsNotFoundHelp(String query) {
    return 'Nobody\'s name contains “$query”.';
  }

  @override
  String get vpnSyncAndPublish => 'Publish verified profiles';

  @override
  String vpnSyncAndPublishDone(int published, int total) {
    return 'Profiles published to Drive: $published of $total';
  }

  @override
  String vpnSyncAndPublishUpToDate(int total) {
    return 'All $total profiles on Drive are already up to date.';
  }

  @override
  String vpnSyncAndPublishPartial(int uploaded, int total, int upToDate) {
    return '$uploaded of $total published to Drive ($upToDate already up to date).';
  }

  @override
  String vpnSyncAndPublishWithErrors(int uploaded, int failed, int total) {
    return '$uploaded published, $failed failed of $total.';
  }

  @override
  String get vpnSyncServerUnverified =>
      'Server check failed. Current profiles were not published; the previous verified links remain available.';

  @override
  String get vpnSyncAndPublishDeferred =>
      'Upload postponed: the app is busy with another action. Try again later.';

  @override
  String get publicationNotConfigured =>
      'Drive publication is not set up, so profiles are not uploaded.';

  @override
  String get publicationDisabledNotice =>
      'Drive publication is switched off in Settings → Client profiles, so profiles are not uploaded.';

  @override
  String get publicationPreviousVerified =>
      'Current profile is unverified. The previous verified link remains available.';

  @override
  String get vpnSyncAndPublishFailed =>
      'Failed to fully sync with servers or publish to Drive.';

  @override
  String get vpnNoUsers => 'No clients yet';

  @override
  String get vpnLogin => 'Client login';

  @override
  String get vpnName => 'Display name';

  @override
  String get vpnEnabled => 'Enabled';

  @override
  String get vpnDisabled => 'Disabled';

  @override
  String get vpnSave => 'Save';

  @override
  String get vpnInbounds => 'VLESS';

  @override
  String get vpnAddInbound => 'Add inbound';

  @override
  String get vpnInboundHelp =>
      'Each client receives personal access to enabled inbounds with an open lock. Close the lock to reserve an inbound for internal use.';

  @override
  String get vpnNoInbounds => 'No inbounds on this server';

  @override
  String get vpnTransport => 'Transport';

  @override
  String get vpnSecurity => 'Security';

  @override
  String get vpnListen => 'Listen address';

  @override
  String get vpnPort => 'Listen port';

  @override
  String get vpnEndpoint => 'Inbound address (IP or domain)';

  @override
  String get vpnExternalPort => 'Inbound port for connections';

  @override
  String get vpnSni => 'Server name (SNI)';

  @override
  String get vpnTarget => 'REALITY target (host:port)';

  @override
  String get vpnTargetInvalid =>
      'Enter a host and port in Latin letters: example.com:443 or [2001:db8::1]:443. Write a non-Latin domain as xn--….';

  @override
  String get vpnSniInvalid =>
      'Enter a domain name in Latin letters, without a port. Write a non-Latin domain as xn--….';

  @override
  String get vpnPath => 'XHTTP path';

  @override
  String get vpnHost => 'XHTTP Host (optional)';

  @override
  String get vpnMode => 'XHTTP mode';

  @override
  String get vpnCertificate => 'Certificate chain file on server';

  @override
  String get vpnCertificateKey => 'Certificate private key file on server';

  @override
  String get vpnTlsHelp =>
      'Use an existing certificate for the SNI domain. Certificate issuance and renewal are separate tasks.';

  @override
  String get vpnRegion => 'Add the explicit RU tag for template filters';

  @override
  String get vpnDeleteInbound => 'Delete inbound and its client access';

  @override
  String get vpnDeleteHelp =>
      'The next plan will remove this inbound and its orphaned server client records. Clients in this app remain.';

  @override
  String get vpnPlan => 'Client access plan';

  @override
  String get vpnPlanHelp =>
      'Apply the listed inbounds and personal access through 3x-ui. A private configuration backup is saved on each server. Xray restarts at completion; connections may briefly pause. Existing clients keep their credentials.';

  @override
  String get vpnPrepare => 'Prepare access plan';

  @override
  String get vpnApply => 'Apply plan to all listed servers';

  @override
  String get vpnPending =>
      'Access changes are pending on one or more servers. A complete current profile is not ready yet.';

  @override
  String get vpnPendingReadback =>
      'The server has not confirmed this resource yet.';

  @override
  String get vpnPendingProbe =>
      'A connection check left its test client in this resource on the server. It is removed when the check ends; refresh afterwards.';

  @override
  String get vpnPendingSettings =>
      'The server reported different settings for this resource.';

  @override
  String get vpnPendingClient =>
      'This client is missing from the confirmed server state.';

  @override
  String get vpnPendingIdentity =>
      'The saved server identity must be reviewed before this access can be issued.';

  @override
  String get vpnPendingReview =>
      'The managed server resource changed and requires review.';

  @override
  String get vpnPendingResource =>
      'The access resource is no longer present in the current configuration.';

  @override
  String get vpnProfile => 'Personal Mihomo profile';

  @override
  String get vpnShowProfile => 'Show profile and client credentials';

  @override
  String get vpnSaveProfile => 'Save YAML';

  @override
  String get vpnCopyProfile => 'Copy YAML';

  @override
  String get vpnProfileSaved => 'Profile saved';

  @override
  String get vpnLastProfile =>
      'The current profile is not ready. The last valid version was retained.';

  @override
  String get vpnPreviousProfileLink =>
      'This QR still points to the last verified profile and does not include the pending changes.';

  @override
  String get vpnRegenerateProfile => 'Recheck servers and regenerate profile';

  @override
  String get vpnRegeneratingProfile =>
      'Rechecking servers and regenerating the profile…';

  @override
  String get vpnProfileRegenerated =>
      'Server state was rechecked and the current profile was regenerated.';

  @override
  String get vpnInvalid =>
      'Check names, addresses, ports and the selected transport/security combination.';

  @override
  String get vpnDuplicate =>
      'Client logins and resource identifiers must be unique.';

  @override
  String get vpnConflict =>
      'Server configuration has changed. Refresh and review the conflict before applying again.';

  @override
  String get vpnConnection =>
      'Connect to this server in the Servers section. Pending access changes are retained.';

  @override
  String get vpnPanelRequired =>
      'Connect to the server to load the panel and inbounds. Client management requires access to the panel API.';

  @override
  String get vpnRunnerNotReady =>
      'The server service needs an update. Open this server to update it.';

  @override
  String get vpnPanelLogin => 'Sign in to 3x-ui on this server to continue.';

  @override
  String get vpnPanelChecking =>
      'Checking 3x-ui on this server. The app sends the changes once the check passes.';

  @override
  String get vpnDeletionOtherDevice =>
      'Another device is removing this client. Open the details to continue on this device.';

  @override
  String get vpnRestoreReview =>
      'Restored from a backup. Open the details to continue.';

  @override
  String get vpnWaitingRemoval =>
      'Waiting for the client removal to finish on this server.';

  @override
  String get vpnServiceMode =>
      'The server is in service mode: new clients are not added to it until it returns.';

  @override
  String get vpnServiceModeOtherDevice =>
      'Another device is bringing this server back from service mode. Retry the return here to continue on this device.';

  @override
  String get vpnStorage =>
      'Could not save the encrypted client database. Retry after resolving the storage error.';

  @override
  String get vpnStorageConflict =>
      'Another application instance changed the client database. Reload before editing.';

  @override
  String get vpnIdentity =>
      'This saved server now has a different address or SSH identity. Its previous access bindings require review.';

  @override
  String get vpnFailed =>
      'The operation was not confirmed. Refresh the server status or retry the saved operation.';

  @override
  String get vpnBusy =>
      'Another operation is still running, so this change was not made. Try again when it finishes.';

  @override
  String get vpnPortBusy =>
      'The listen address or port is unavailable or conflicts with another inbound.';

  @override
  String get vpnPortTaken => 'This port is already in use on this address.';

  @override
  String get vpnPreferredPortsBusy =>
      'Ports 443 and 8443 are in use on this address. Enter a free port.';

  @override
  String get vpnPartial =>
      'Some changes may already be applied. Review the saved job and resume it when ready.';

  @override
  String get vpnApplying => 'Applying the configuration on the server';

  @override
  String get vpnChecking => 'Verifying the applied configuration';

  @override
  String get vpnPrepareStep => 'Checking preconditions and saving the backup';

  @override
  String get vpnEdit => 'Edit';

  @override
  String get vpnRefreshProfiles => 'Rebuild profiles';

  @override
  String get vpnSnapshot => 'Last observation';

  @override
  String get vpnChanged => 'Changes awaiting approval';

  @override
  String get vpnEmptyTemplate => 'Choose a base YAML file in Settings.';

  @override
  String get vpnNoAccess =>
      'No active inbounds are configured for this client yet.';

  @override
  String get protocolSoftware => 'Component updates';

  @override
  String get protocolExisting =>
      'An existing installation or modified files were found. Automatic adoption is unavailable.';

  @override
  String get protocolCurrent =>
      'The verified version supported by this app is installed.';

  @override
  String get protocolInstallPlan =>
      'Install the selected server component and verify its executables.';

  @override
  String get protocolUpdatePlan =>
      'Replace the executables. The previous version remains available for recovery; configurations and keys are preserved.';

  @override
  String get protocolConfigurationSeparate =>
      'Installing the software does not create a VPN connection. Endpoint, certificates and peers require separate configuration.';

  @override
  String get protocolGoDependency =>
      'Dependencies: Go 1.26.8 and AWG source verified by SHA-256; Go modules verified against go.sum. Built on the server; requires at least 2000 MiB free space.';

  @override
  String get protocolPrepared => 'Plan verified';

  @override
  String get protocolBuilt => 'Executables ready';

  @override
  String get protocolStaged => 'New version staged';

  @override
  String get protocolSwitched => 'New version installed';

  @override
  String get protocolBuildFailed =>
      'AmneziaWG build failed. Check Go modules connectivity, server memory and disk space.';

  @override
  String get protocolCheckFailed => 'Installed version verification failed.';

  @override
  String get updatesCheck => 'Check for updates';

  @override
  String get updatesCheckedRecently => 'Updates were just checked.';

  @override
  String get updatesAutomatic => 'Check for new versions';

  @override
  String get updatesSuggestions => 'Suggest updates';

  @override
  String get updatesFailed => 'Could not check for updates.';

  @override
  String updatesChecked(String date) {
    return 'Last successful check: $date';
  }

  @override
  String get updatesLatest => 'latest upstream version';

  @override
  String get updatesCompatibility =>
      'The new version has not been verified for compatibility yet.';

  @override
  String updatesAvailable(String component, String current, String latest) {
    return '$component: update available $current → $latest.';
  }

  @override
  String protocolRestart(String services) {
    return 'Services to restart: $services. Connections may be interrupted. A configuration backup remains with the job journal.';
  }

  @override
  String get protocolPrerequisites =>
      'Installation requires Ubuntu x86_64, Python 3.8+/SQLite, systemd 235+ and ca-certificates. Free space: TrustTunnel — 150 MiB; AmneziaWG — 2000 MiB and an available /dev/net/tun.';

  @override
  String get componentManage => 'Manage / update';

  @override
  String get panelObservedHelp =>
      'Existing panel detected. Its inbounds are shown below; the panel settings and existing clients are preserved.';

  @override
  String get panelDiscoveryFailed =>
      'Some panel settings could not be read. Refresh to retry.';

  @override
  String get vpnInternal => 'Internal use';

  @override
  String get vpnClientAccess => 'Assign to clients';

  @override
  String get vpnObserved => 'Existing · outside client management';

  @override
  String get vpnPendingDeletion =>
      'Deleting · waiting for the server to confirm';

  @override
  String get vpnObservedHelp =>
      'Existing settings and clients are preserved. This inbound is not assigned to TunHub clients.';

  @override
  String get panelCliHelp =>
      'Install the official x-ui command from 3x-ui 3.7.0. Panel settings, clients and service remain unchanged.';

  @override
  String get panelCliInstall => 'Install x-ui management menu';

  @override
  String get panelInstallMethod =>
      'Official GitHub release archive and x-ui.sh menu. TunHub installs and configures them in recoverable steps; upstream install.sh is not run.';

  @override
  String get vpnConnectionAddress => 'Inbound connection address';

  @override
  String get vpnConnectionAddressHelp =>
      'Uses the server address and listen port by default. Change these only when the inbound is reached through a different address or port (NAT / reverse proxy).';

  @override
  String get xhttpAdvanced => 'XHTTP settings';

  @override
  String get xhttpDefault => 'Default (leave empty)';

  @override
  String get xmuxHelp =>
      'Connection reuse settings shared by this inbound’s client profiles. maxConcurrency and maxConnections cannot both be greater than zero. Ranges use min-max.';

  @override
  String get xhttpHeaders => 'HTTP headers';

  @override
  String get vpnRegenerateReality => 'Regenerate keys';

  @override
  String get vpnRealityRegenerated =>
      'New REALITY keys and Short ID will be applied with the plan. Client profiles will be rebuilt.';

  @override
  String get vpnRealityKeyPlan =>
      'Apply the selected REALITY key revision and rebuild client profiles.';

  @override
  String get realityScan => 'Check';

  @override
  String get realityScanHelp =>
      'Checks TLS and the certificate from this server using 3x-ui. SNI follows Target until you change it.';

  @override
  String get realityScanFailed =>
      'Could not check the target. Connect to the server and verify panel access.';

  @override
  String get realityFeasible => 'Suitable for REALITY';

  @override
  String get realityNotFeasible => 'Not suitable for REALITY';

  @override
  String get realityScanPrivate => 'The target resolves to a private address.';

  @override
  String get realityScanTls => 'TLS 1.3 was not negotiated.';

  @override
  String get realityScanH2 => 'HTTP/2 (h2) was not negotiated.';

  @override
  String get realityScanCurve => 'X25519 key exchange was not negotiated.';

  @override
  String get realityScanCertificate =>
      'The certificate is not valid for this SNI or is not trusted.';

  @override
  String get realityScanUnavailable =>
      'The target could not complete a TLS handshake.';

  @override
  String get realitySniUsed => 'SNI used';

  @override
  String get realityCertificate => 'Certificate';

  @override
  String get realityCertificateExpiry => 'Certificate expires';

  @override
  String get realityKeyExchange => 'Key exchange';

  @override
  String get realityLatency => 'Latency, ms';

  @override
  String get realityCertificateNames =>
      'Names from the certificate — select an SNI, then scan again';

  @override
  String get softwareTitle => 'Server components';

  @override
  String get softwareInstall => 'Install';

  @override
  String get softwareInspect => 'Inspect installation';

  @override
  String get softwarePreparing => 'Preparing…';

  @override
  String get softwareStop => 'Stop';

  @override
  String get softwareFailed =>
      'The update did not complete. Retry checks what is already done on the server.';

  @override
  String get softwareUpdate => 'Update';

  @override
  String get softwareUpdateAvailable => 'Update available';

  @override
  String get softwarePanelAccess => 'Panel access';

  @override
  String get panelAutomaticAddress =>
      'A free port and random panel path are assigned automatically.';

  @override
  String get panelUpdateManual =>
      'A new version is available. Applying 3x-ui/Xray updates in the app is not supported yet; use the x-ui command on the server.';

  @override
  String get aptNotChecked => 'Not checked';

  @override
  String get aptUpToDate => 'Up to date';

  @override
  String get aptRestartRequired => 'Restart required';

  @override
  String get aptPackages => 'Packages';

  @override
  String get aptTitle => 'Ubuntu updates';

  @override
  String get aptUpdate => 'Refresh APT indexes';

  @override
  String get aptUpgrade => 'Upgrade packages';

  @override
  String get aptUpdatePlan =>
      'Refresh available package lists (apt update). Installed packages will stay as they are.';

  @override
  String get aptUpgradePlan =>
      'Upgrade the listed packages using the current APT indexes. Keep local configuration files. No packages are removed; new dependencies and reboot are separate actions. Services may restart.';

  @override
  String get aptCurrent =>
      'No upgrades in the current indexes. Refresh APT indexes to check again.';

  @override
  String aptPackageCount(int count) {
    return 'Packages to upgrade: $count';
  }

  @override
  String get aptReboot =>
      'The server requires a reboot. Restart it when convenient.';

  @override
  String get aptUpdating => 'Refreshing APT indexes…';

  @override
  String get aptUpgrading => 'Upgrading Ubuntu packages…';

  @override
  String get aptFailed =>
      'APT did not complete the command. Check repositories, disk space and package manager locks, then prepare a new plan.';

  @override
  String get aptConflict =>
      'The package state changed. Prepare a new upgrade plan.';

  @override
  String get aptInterrupted =>
      'The upgrade may be partially applied. Check APT on the server before preparing a new plan; an interrupted command is not repeated automatically.';

  @override
  String get serverDetails => 'Server and network details';

  @override
  String get panelConnectTitle => 'Sign in to 3x-ui';

  @override
  String get panelAuthFailed =>
      '3x-ui rejected the panel username or password. Check the panel account; SSH credentials are separate.';

  @override
  String get panelUnreachable =>
      'The runner could not reach the panel API. Check that x-ui is running and that its listening address and HTTPS certificate are valid.';

  @override
  String get panelConnectUnsupported =>
      'Could not identify a unique systemd panel at this port. Docker API connections are not supported yet.';

  @override
  String get panelLoginLimited =>
      '3x-ui temporarily blocked login attempts. Wait before trying again.';

  @override
  String get panelNotReady =>
      '3x-ui on the server is not ready yet: Xray is not running or the panel settings have changed. Try again later.';

  @override
  String get panelUsername => 'Panel username';

  @override
  String get panelConnectHelp =>
      'Enter the 3x-ui administrator account to view and edit through its API. Access will be saved for future connections.';

  @override
  String get observedClientsKept =>
      'Existing clients and settings outside this plan are preserved.';

  @override
  String get observedFullConfig => 'Full configuration';

  @override
  String get observedEditPlan =>
      'Save changes to the existing inbound and restart Xray. Active connections may be interrupted.';

  @override
  String get componentUpdateUnverified =>
      'The new version is not verified by the app yet.';

  @override
  String get observedTransportJson => 'Transport settings (JSON)';

  @override
  String get observedTransportInvalid =>
      'The JSON is invalid: it must be an object, with realitySettings and xhttpSettings as objects. Fix it to save or to edit the fields.';

  @override
  String get panelUpdateSummary =>
      'Save settings and clients, create a backup, and update 3x-ui together with Xray. VPN connections will briefly stop during the restart.';

  @override
  String get panelUpdateRecovery =>
      'On failure, the backup remains on the server. Resume checks files already replaced. The database is not rolled back automatically.';

  @override
  String get panelUpdateCompatibility =>
      'Only verified versions of a standard 3x-ui (systemd, SQLite) are updated.';

  @override
  String get panelUpdatePreparing => 'Checking the installed panel';

  @override
  String get panelUpdateBackup => 'Saving a backup and validating Xray';

  @override
  String get panelUpdateSwitching => 'Updating 3x-ui and Xray, restarting';

  @override
  String get panelLoginOnce =>
      'Sign in to 3x-ui. Your credentials will be saved for future connections.';

  @override
  String get panelLoginRequiredFields =>
      'Enter the panel username and password.';

  @override
  String get panelUpdateCoreCompatibility =>
      'Xray 26.9.8/26.9.9 is incompatible with the verified Mihomo REALITY profiles. This plan uses compatible core 26.7.28; if already installed, its version stays the same.';

  @override
  String get awgAdd => 'Add interface';

  @override
  String get awgRefresh => 'Refresh state';

  @override
  String get awgEmpty => 'No managed AWG interfaces yet.';

  @override
  String get awgConfirmed => 'Configuration confirmed on server';

  @override
  String get awgHandshake => 'Last handshake';

  @override
  String get awgNoHandshake => 'Client has not connected yet';

  @override
  String get awgEndpoint => 'Connection IP or domain';

  @override
  String get awgPort => 'UDP port';

  @override
  String get awgExternalPort => 'External UDP port (NAT)';

  @override
  String get awgAdvanced => 'Advanced settings';

  @override
  String get awgPool => 'Client IPv4 pool (CIDR)';

  @override
  String get awgPool6 => 'IPv6 ULA pool /64 (optional)';

  @override
  String get awgDefaultsHelp =>
      'Defaults follow AmneziaVPN 3.1. Client keys and addresses are generated automatically and retained when profiles are rebuilt. S1–S4 must match when RandomTrailers is enabled.';

  @override
  String get awgCps => 'Initial obfuscation packet I1';

  @override
  String get awgNetworkPlan =>
      'The plan enables IP forwarding and this interface’s UDP, forwarding and NAT rules. Shared settings update all client profiles; connections may briefly stop.';

  @override
  String get awgPrerequisites =>
      'A new interface requires managed AmneziaWG, TUN, iptables/ip6tables and administrator access.';

  @override
  String get awgPoolConflict =>
      'The pool overlaps an existing route or interface. Choose another range.';

  @override
  String get awgPoolFull => 'The pool has insufficient free client addresses.';

  @override
  String get awgObserved => 'Existing installations';

  @override
  String get awgPeersPreserved =>
      'Existing peers, keys and untouched fields will be preserved. Update previously issued client configurations after changing shared parameters.';

  @override
  String get awgExternalUnsupported =>
      'Read-only: this installation has no verified editing adapter yet.';

  @override
  String get awgDockerPortHelp =>
      'Docker publishes this port, so it is preserved when editing. Moving it requires recreating the container with a new port mapping.';

  @override
  String get ttAdd => 'Add endpoint';

  @override
  String get ttEmpty => 'No managed TrustTunnel endpoints yet.';

  @override
  String get ttPort => 'Listening port';

  @override
  String get ttExternalPort => 'Connection port (external port for NAT)';

  @override
  String get ttDomain => 'TLS domain (SNI)';

  @override
  String get ttOutbound => 'Outbound connection';

  @override
  String get ttDirect => 'Direct';

  @override
  String get ttSocksAddress => 'SOCKS5 address and port';

  @override
  String get ttSocksHelp =>
      'For example, 127.0.0.1:1080 on this server. A local SOCKS5 proxy without authentication is supported; UDP also requires UDP support in SOCKS5 and its upstream route.';

  @override
  String get ttIpv6 => 'Allow outgoing IPv6';

  @override
  String get ttAllowPrivate => 'Allow access to private networks';

  @override
  String get ttRotate => 'Replace passwords for all clients of this endpoint';

  @override
  String get ttRegeneratePasswords => 'Regenerate passwords';

  @override
  String get ttPasswordsRegenerated =>
      'New passwords for all clients will be applied with the plan. Client profiles will be rebuilt.';

  @override
  String get ttCertificates => 'TLS certificates';

  @override
  String get ttAddCertificate => 'Add or issue certificate';

  @override
  String get ttCertificateSource => 'Certificate source';

  @override
  String get ttServerFiles => 'Existing server files';

  @override
  String get ttImportPem => 'Import PEM files';

  @override
  String get ttIssueAcme => 'Issue with ACME HTTP-01';

  @override
  String get ttFilesHelp =>
      'Pick found files or enter server paths. Their issuer keeps renewing them; linked TrustTunnel services restart after a change.';

  @override
  String get ttImportHelp =>
      'Pick the full chain and its private key. After a renewal, import the new files.';

  @override
  String get ttExpectedIps => 'Expected domain IPs, separated by commas';

  @override
  String get ttAcmeEmail => 'Email for ACME registration';

  @override
  String get ttAcmeHelp =>
      'The domain must point to this server and TCP port 80 must be open. Let’s Encrypt issues the certificate and it renews automatically.';

  @override
  String get ttDeleteCertificate => 'Delete certificate';

  @override
  String get ttDeleteCertificateHelp =>
      'The certificate, its key and its renewal are removed from the server.';

  @override
  String get ttCertInUse =>
      'An endpoint uses this certificate. Choose another certificate for it first.';

  @override
  String get ttExpiry => 'Valid until';

  @override
  String get ttLastSuccess => 'Last successful check';

  @override
  String get ttNextCheck => 'Next check';

  @override
  String get ttExpirySoon => 'Certificate expires in less than 21 days.';

  @override
  String get ttRenewAcme => 'Automatic renewal with Certbot';

  @override
  String get ttRenewExternal => 'Renewed by the existing issuer';

  @override
  String get ttRenewImport => 'Update by importing renewed files';

  @override
  String get ttRestartPlan =>
      'After a certificate or configuration change, restart TrustTunnel and verify the service. Active connections may be interrupted briefly.';

  @override
  String get ttDnsChecked => 'DNS matches the selected IPs';

  @override
  String get ttCertbotPresent => 'Installed Certbot';

  @override
  String get ttCertbotInstall =>
      'Install Certbot and its required dependencies';

  @override
  String get ttPreserveUsers =>
      'Existing users, passwords and untouched configuration fields are preserved.';

  @override
  String get ttKeepCertificate => 'Keep existing certificate';

  @override
  String get ttChooseCertificate => 'Select certificate';

  @override
  String get ttNeedCertificate =>
      'Select an existing certificate or issue one for the entered SNI.';

  @override
  String get ttCertificatePending =>
      'Certificate issuance was submitted to the server. The certificate will be selected automatically after it succeeds.';

  @override
  String get ttPrerequisites =>
      'Install the verified TrustTunnel version first.';

  @override
  String get ttUnsupported =>
      'This TrustTunnel installation or configuration is not supported for editing.';

  @override
  String get ttSocksFailed =>
      'SOCKS5 did not accept a connection without authentication. Check its address, port and configuration.';

  @override
  String get ttCertInvalid =>
      'Certificate validation failed: check domain, validity, full chain and matching private key.';

  @override
  String get ttRestartFailed =>
      'TrustTunnel did not start with the expected certificate. The previous certificate was restored where available; check server status.';

  @override
  String get ttDnsFailed => 'Unable to resolve the domain’s A/AAAA records.';

  @override
  String get ttDnsMismatch =>
      'The domain points to a different IP. Set its A/AAAA records to this server’s IPs and try again.';

  @override
  String get ttAcmePortBusy =>
      'TCP port 80 is occupied. HTTP-01 standalone issuance cannot start.';

  @override
  String get ttCertbotRequired =>
      'Certbot could not be installed after refreshing the APT indexes. Check the Ubuntu repositories and retry this request.';

  @override
  String get ttAcmeFailed =>
      'ACME issuance or renewal failed. Check public DNS, port 80 reachability and the ACME log on the server.';

  @override
  String get ttAcmeRateLimited =>
      'Let’s Encrypt’s limit for this domain is reached. Wait until it resets (from an hour to a week, depending on the limit) and try again.';

  @override
  String get ttAcmeDnsFailed =>
      'Let’s Encrypt could not find the domain in public DNS. Check that its A or AAAA record exists and points to this server.';

  @override
  String get ttAcmeUnreachable =>
      'Let’s Encrypt could not reach this server on TCP port 80. Check the server firewall and the hosting provider’s port filtering.';

  @override
  String get backupTitle => 'Backups';

  @override
  String get backupHelp =>
      'Save servers, clients, keys, templates and change history in an encrypted file to restore on another installation.';

  @override
  String get backupExport => 'Back up';

  @override
  String get backupImport => 'Restore';

  @override
  String get backupPassword => 'Backup password';

  @override
  String get backupRepeat => 'Repeat password';

  @override
  String get backupPasswordHelp =>
      'Use a separate password of at least 12 characters. Restoration requires the file and this password. The app does not save it.';

  @override
  String get backupPasswordMismatch =>
      'Enter at least 12 characters; both fields must match when creating a backup.';

  @override
  String get backupInvalid =>
      'Incorrect password or damaged backup. Your data was not replaced.';

  @override
  String get backupVersion =>
      'This app version does not support the backup format.';

  @override
  String get backupTooLarge => 'The backup exceeds 64 MiB.';

  @override
  String get backupChanged =>
      'Data changed after the preview. Select the backup again and review its contents.';

  @override
  String get backupStorage =>
      'Could not read or write storage. Restoration was not applied.';

  @override
  String get backupFileError =>
      'Could not read or save the file. Check access and try again.';

  @override
  String get backupWorking => 'Processing backup…';

  @override
  String get backupSaved => 'Encrypted backup saved.';

  @override
  String backupSummary(String date, int servers, int users) {
    return 'Created: $date\nServers: $servers\nClients: $users';
  }

  @override
  String get backupReplaceHelp =>
      'Current servers, clients and templates will be replaced by the backup. Save a separate backup of your current data first if you need it. SSH connections will close. The app will reopen the restored workspace; unfinished VPN operations will require a new decision. This device’s preferences will be retained.';

  @override
  String get backupActiveWork =>
      'Wait for the current operation or data save to finish, then try again.';

  @override
  String get backupClose => 'Close';

  @override
  String get backupCancel => 'Cancel';

  @override
  String get backupReplace => 'Replace and restore';

  @override
  String get backupSelect => 'Select file';

  @override
  String get backupOperationReview =>
      'This operation came from another device or a backup and is not submitted automatically. Check the server and approve a new plan, or choose to cancel or retry the existing job.';

  @override
  String get backupReviewServer => 'Check server state';

  @override
  String get syncEffectsBlocked =>
      'Resolve change conflicts in Settings first. Server actions and profile export are paused.';

  @override
  String get googleAccountHelp => 'Sign in to Google to sync your devices.';

  @override
  String get googleSignIn => 'Sign in to Google';

  @override
  String get googleSwitchAccount => 'Switch account';

  @override
  String get googleSignOut => 'Sign out';

  @override
  String get googleWorking => 'Connecting to Google…';

  @override
  String get googleConfigurationError =>
      'Google sign-in is not configured for this build. Check the Android client and app certificate.';

  @override
  String get googleDenied =>
      'Google Drive access was not granted. Sign in again and allow access.';

  @override
  String get googleNetworkError =>
      'Could not reach Google. Check your connection and sign in again.';

  @override
  String get googleStorageError =>
      'Could not save the account in secure storage. Try again.';

  @override
  String get googleReauthorize => 'Please sign in to Google again.';

  @override
  String get googleUnavailable =>
      'Google sign-in is unavailable. Check Google Play services and try again.';

  @override
  String get autoSyncTitle => 'Automatic sync';

  @override
  String get autoSyncDisabled => 'Automatic sync is off.';

  @override
  String get autoSyncWaiting => 'Waiting to sync';

  @override
  String get autoSyncWorking => 'Exchanging data with Google Drive…';

  @override
  String get autoSyncDone => 'Synced';

  @override
  String get autoSyncEditing =>
      'A newer version from Google Drive is downloaded. It is applied as soon as editors and dialogs are closed and current operations finish.';

  @override
  String autoSyncEditingBecause(String reasons) {
    return 'A newer version from Google Drive is downloaded. It is applied as soon as nothing holds it. Now: $reasons.';
  }

  @override
  String get autoSyncBlockerSeparator => '; ';

  @override
  String get autoSyncBlockerServerOpen => 'a server page is open';

  @override
  String get autoSyncBlockerServerUnsaved => 'a server has unsaved changes';

  @override
  String get autoSyncBlockerServerWork => 'a server is being connected or read';

  @override
  String get autoSyncBlockerVpnWork => 'changes are being applied on servers';

  @override
  String get autoSyncBlockerConnectionChecks =>
      'client connections are being checked';

  @override
  String get autoSyncBlockerPublication =>
      'client profiles are being published';

  @override
  String get autoSyncBlockerSelection => 'selection mode is on';

  @override
  String get autoSyncBlockerBaseConfig =>
      'the base config is being saved or imported';

  @override
  String get autoSyncBlockerDiagnostics => 'diagnostics is running';

  @override
  String get autoSyncBlockerDialog => 'a dialog or another page is open';

  @override
  String get autoSyncConflict =>
      'This device has unsent changes, and Google Drive holds a different version. Nothing was overwritten: the changes stay on this device and are not uploaded automatically.';

  @override
  String get autoSyncError =>
      'The exchange did not finish. Your data is saved on this device. The next attempt happens after the next edit, or when the app enters the background or you return to it.';

  @override
  String get autoSyncRetrying =>
      'No connection to Google Drive. Your data is saved on this device; the app will retry automatically.';

  @override
  String get autoSyncRemoteNewer =>
      'Google Drive has a newer version. It loads when you return to the app; nothing was uploaded from this device.';

  @override
  String get autoSyncDiverged =>
      'This device has unsent changes, and Google Drive holds another version. Automatic exchange is paused and nothing was overwritten. Choose which data to keep.';

  @override
  String get autoSyncDivergedShort => 'Choose a version of your data';

  @override
  String get autoSyncChooseVersion => 'Choose version';

  @override
  String get autoSyncChooseTitle => 'Which data to keep?';

  @override
  String get autoSyncChooseHelp =>
      'Nothing is merged: one of the versions remains. Unfinished server operations and client deletions are kept either way.';

  @override
  String get autoSyncKeepLocal => 'Keep this device\'s data';

  @override
  String get autoSyncTakeCloud => 'Take from the cloud';

  @override
  String get autoSyncKeepLocalEffect =>
      'The version in Google Drive will be replaced.';

  @override
  String get autoSyncTakeCloudEffect =>
      'Unsent changes on this device will be replaced.';

  @override
  String autoSyncVersionSaved(String time, String device) {
    return 'Saved $time · $device';
  }

  @override
  String get autoSyncVersionUnknownTime => 'time unknown';

  @override
  String get autoSyncVersionUnknownDevice => 'device not named';

  @override
  String get autoSyncThisDevice => 'this device';

  @override
  String get autoSyncChoiceBlocked =>
      'Close editors and dialogs first and wait for operations to finish, then choose the version again.';

  @override
  String get autoSyncOtherWorkspace =>
      'Google Drive holds data started separately on another device, and this device has data of its own. Nothing was overwritten. Choose which data to keep.';

  @override
  String get autoSyncOtherWorkspaceHelp =>
      'These are two separate sets of data: one of them remains whole, nothing is merged. Unfinished server operations of the replaced data are not kept.';

  @override
  String get autoSyncOtherKeepLocalEffect =>
      'The data in Google Drive will be replaced. Your other devices will be asked the same question.';

  @override
  String get autoSyncOtherTakeCloudEffect =>
      'All data on this device will be replaced with the data from Google Drive.';

  @override
  String get autoSyncReplaceCloudTitle => 'Replace the data in Google Drive?';

  @override
  String get autoSyncReplaceCloudHelp =>
      'Servers and clients saved in Google Drive from other devices will be removed from it. Devices that hold them will be asked which data to keep.';

  @override
  String get autoSyncReplaceCloud => 'Replace';

  @override
  String get autoSyncUpdateRequired =>
      'The data in Google Drive was saved by a newer version of TunHub. Update the app on this device. Until then nothing is downloaded from or sent to Google Drive; the data on this device is unchanged.';

  @override
  String get restoredCacheRunning =>
      'Server data is being read again in the background after sync. Data saved on this device is shown meanwhile.';

  @override
  String restoredCacheStale(int count, String date) {
    return 'Servers not read again: $count. Showing data from $date. Profiles already published can be opened from Google Drive.';
  }

  @override
  String restoredCacheMissing(int count) {
    return 'Servers not read again: $count. This device has no saved data about them. Profiles already published can be opened from Google Drive.';
  }

  @override
  String restoredCacheServerIssue(String server, String reason) {
    return '$server: $reason';
  }

  @override
  String get profilePublishedDriveHelp =>
      'This device has not built the profile yet: it needs data from the servers. You can open the file already published in Google Drive.';

  @override
  String get profileOpenPublished => 'Open published file';

  @override
  String get profilePublishedMissing =>
      'Google Drive has no file of this client published by link.';

  @override
  String get profilePublishedFailed =>
      'Could not open the published file. Check the connection to Google Drive and try again.';

  @override
  String get profilePublishedFromDrive =>
      'Published file from Google Drive. It was not rebuilt on this device.';

  @override
  String get autoSyncPairing =>
      'Sign in to the same Google account on your devices and use them in turn. Changes upload 30 seconds after an edit and when the app closes or enters the background; a device without unsent changes loads the newer version at launch and when you return to the app.';

  @override
  String get googleDesktopConfigurationError =>
      'Google sign-in is not configured. Select a Desktop OAuth client JSON from your Google project when prompted.';

  @override
  String get googleDesktopUnavailable =>
      'Could not open Google sign-in in the system browser. Check your default browser and try again.';

  @override
  String get googleDesktopWaiting =>
      'Complete sign-in in your browser, then return here. On first setup, select your Google Desktop client file if prompted.';

  @override
  String get googleCancelSignIn => 'Cancel sign-in';

  @override
  String get publicationTitle => 'Profile publication';

  @override
  String get publicationHelp =>
      'Automatically save client YAML profiles to Google Drive and update the same file. Set up the folder on one device, then sync the others.';

  @override
  String get publicationAuthorize => 'Allow publishing to Drive';

  @override
  String get publicationAuthorizeHelp =>
      'Grant TunHub access to its sync data and published client files in Google.';

  @override
  String get publicationAccess => 'Profile access';

  @override
  String get publicationPrivate => 'Private file';

  @override
  String get publicationLink => 'Anyone with the link';

  @override
  String get publicationLinkHelp =>
      'Anyone with the link can download the profile and its client credentials.';

  @override
  String get publicationPrivateHelp =>
      'The file is saved in Drive. A subscription URL requires access for anyone with the link.';

  @override
  String get publicationFolder => 'Folder';

  @override
  String get publicationNewFolder => 'Create TunHub profiles folder';

  @override
  String get publicationChooseFolder => 'Choose a folder accessible to the app';

  @override
  String get publicationEnable => 'Set up publication';

  @override
  String get publicationAuto => 'Automatic publication';

  @override
  String get publicationCompleteSetup => 'Complete folder setup';

  @override
  String get publicationMissing =>
      'The file or folder is unavailable. Check Drive access and trash; the existing binding is preserved.';

  @override
  String get publicationConflict =>
      'The Drive version changed. Sync devices and review the conflict; the file was not overwritten.';

  @override
  String get publicationForceOverwrite => 'Force overwrite';

  @override
  String get publicationAccountMovedTitle =>
      'Publication is in another Google project';

  @override
  String get publicationAccountChanged =>
      'Publication is set up for another Google account or project. Sign in to that account or move publication to the current one.';

  @override
  String get publicationRelink =>
      'This client\'s link was published from another Google project, or its file is unavailable. Rebind the previous file to keep the subscription link, or create a new link.';

  @override
  String get publicationRelinkAction => 'Rebind file';

  @override
  String get publicationNewLink => 'New link';

  @override
  String get publicationNewLinkTitle => 'Create a new link?';

  @override
  String get publicationNewLinkMessage =>
      'The profile will be published to a new file with a different link. The subscription with the previous link stops updating: the new link has to be given to the client again.';

  @override
  String get publicationAdopt => 'Move to this account';

  @override
  String get publicationAdoptTitle => 'Move publication?';

  @override
  String get publicationAdoptMessage =>
      'A new folder for profiles is created in the current Google account. Previous links keep working but are not updated until you rebind each client\'s file through Google’s picker.';

  @override
  String get publicationLinkUnavailable =>
      'The link does not return the expected YAML without Google sign-in. Retry the check later.';

  @override
  String get publicationNetwork =>
      'Drive is temporarily unavailable. Publication remains queued.';

  @override
  String get publicationWaiting => 'Waiting to publish';

  @override
  String get publicationFailed =>
      'Publication is incomplete. Check settings and retry.';

  @override
  String get publicationPublished => 'Profile published';

  @override
  String get publicationRetry => 'Retry publication';

  @override
  String publicationClientsFailed(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count client profiles were not published',
      one: '$count client profile was not published',
    );
    return '$_temp0';
  }

  @override
  String get publicationCopyLink => 'Copy profile link';

  @override
  String get uiGoogleDrive => 'Google Drive';

  @override
  String get uiAppearance => 'Appearance & language';

  @override
  String get uiActions => 'Actions';

  @override
  String get uiProtocols => 'Protocols';

  @override
  String get uiMaintenance => 'Maintenance';

  @override
  String get uiConnection => 'Connection';

  @override
  String get uiDisconnectBeforeDelete =>
      'Finish active operations and disconnect SSH before deleting.';

  @override
  String get uiQrCopyHint => 'Tap the QR to copy the link';

  @override
  String get uiLinkCopied => 'Link copied';

  @override
  String get uiCopyFailed =>
      'Could not copy the link. Tap the QR code to retry.';

  @override
  String get uiPreviewYaml => 'Preview YAML';

  @override
  String get uiProfileDetails => 'Profile details';

  @override
  String get uiOperationPending => 'Operation needs attention';

  @override
  String get vpnDeleteUser => 'Delete client';

  @override
  String get vpnDeleteExplanation =>
      'The client will leave the list. Access on unavailable servers will be revoked after reconnecting. The name and login can be used again.';

  @override
  String get vpnDeleteFile =>
      'Also move the configuration file to Google Drive trash';

  @override
  String get vpnRevocationPending => 'Waiting to revoke access';

  @override
  String get vpnRevoking => 'Revoking access';

  @override
  String get vpnDeleteFilePending =>
      'Access revoked. Waiting to delete the file';

  @override
  String get vpnAccessRevoked => 'Access revoked';

  @override
  String get vpnRevocationFailed =>
      'Revocation is incomplete. Check the server and retry.';

  @override
  String get vpnUserDeleted =>
      'This client record was deleted. You can create a new client with the same name and login.';

  @override
  String get vpnNodeName => 'Node name';

  @override
  String get uiDeleteServer => 'Delete server';

  @override
  String get vpnConnectToManage =>
      'Connect to manage inbounds and client access.';

  @override
  String get catalogEdit => 'Edit list';

  @override
  String catalogSelected(int count) {
    return 'Selected: $count';
  }

  @override
  String get catalogDeleteSelected => 'Delete selected';

  @override
  String get catalogSelectAll => 'Select all / clear selection';

  @override
  String get catalogExitEditing => 'Exit editing';

  @override
  String catalogDeleteServerBusy(String name) {
    return '“$name” is busy with another operation. Wait for it to finish and try again.';
  }

  @override
  String catalogDeleteServerUnsaved(String name) {
    return '“$name” has unsaved connection changes. Save or discard them, then delete the server.';
  }

  @override
  String get catalogDeleteServersChanged =>
      'The server list changed meanwhile. Check it and delete again.';

  @override
  String get catalogDeleteServerResources =>
      'Delete these servers and their connection details from this device? Their VPN resources (protocols and client connections) will be removed from local profiles. On the VPS they keep working: nothing there will be changed.';

  @override
  String get catalogDeleteServerUnfinishedTitle =>
      'Operations on the server are not finished';

  @override
  String get catalogDeleteServerUnfinished =>
      'A client access revocation or another operation on these servers has not finished. Access already issued may stay active on the VPS, and this device will no longer revoke it: unfinished revocations stay recorded as unconfirmed. VPN resources of these servers will be removed from local profiles. Nothing on the VPS will be changed.';

  @override
  String get catalogDeleteServerAnyway => 'Delete anyway';

  @override
  String get publicationBindTitle => 'Client configuration file';

  @override
  String get publicationBindHelp =>
      'Paste the existing Google Drive link or choose a file. Grant access through Google’s picker for files this app cannot access yet: with the field filled in, it shows only that file.';

  @override
  String get publicationFileLink => 'Google Drive link or file ID';

  @override
  String get publicationInspect => 'Check file';

  @override
  String get publicationPickFile => 'Choose in Google Drive';

  @override
  String get publicationPickerSetupHelp =>
      'Configure Google Picker in Settings → Drive: API key and numeric Project number from the same Google Cloud project. Enable Drive API and Picker API in that project.';

  @override
  String get publicationPickerWaiting =>
      'Choose a file in your browser, then return to TunHub. Cancel ends the session.';

  @override
  String get publicationFileAccessHelp =>
      'File not found or not yet accessible to TunHub. Use the \'Choose in Google Drive\' button above to grant access. Pasting a file ID works only for files this app already has access to.';

  @override
  String get publicationBindReplace =>
      'Confirmation replaces this file with the client profile and enables future updates to the same ID. The previous file keeps its contents and access, and stops receiving updates. An interrupted replacement can be reviewed again or changed to another file.';

  @override
  String get publicationOldContent => 'Current file contents';

  @override
  String get publicationNewContent => 'Replacement profile';

  @override
  String get publicationBindConfirm => 'Replace and bind';

  @override
  String get publicationPickerSettings => 'Google Drive file selection';

  @override
  String get publicationPickerApiKey => 'Public API key';

  @override
  String get publicationPickerProject => 'Project number (numeric)';

  @override
  String get publicationBindPending =>
      'Rebinding is pending. The previous link remains available until the new link is verified.';

  @override
  String get publicationCheckPending =>
      'This device has not checked the published file yet. The link stays the same; the file is checked and updated only if it differs.';

  @override
  String get publicationChangeFile => 'Change file / link';

  @override
  String get publicationSaveClientFirst =>
      'Save client changes before changing the link.';

  @override
  String get publicationBindSetupHelp =>
      'First set up and enable publication in Settings → Client profiles.';

  @override
  String get publicationBindInvalid =>
      'Choose an editable UTF-8 text file using a Google Drive link. Folders, Google Docs and another client’s files cannot be used.';

  @override
  String get uiSyncOptions => 'Sync options';

  @override
  String get uiPairDevice => 'Connect another device';

  @override
  String get uiSystemUpdate => 'Update system';

  @override
  String get uiSystemUpdateHelp =>
      'Refresh the package list and install available Ubuntu package updates.';

  @override
  String get uiCheck => 'Check';

  @override
  String get uiPublicAddresses => 'Public IP addresses';

  @override
  String get uiNoPublicAddresses => 'No public addresses found';

  @override
  String get uiOffline => 'Disconnected';

  @override
  String get uiProtocolClients => 'Client access';

  @override
  String get uiServices => 'Services & updates';

  @override
  String get uiNetworkSsh => 'Network & SSH';

  @override
  String get uiAccount => 'Account';

  @override
  String get uiInterface => 'Interface';

  @override
  String get uiInterfaceHelp => 'Theme and app language';

  @override
  String get uiSynchronization => 'Synchronization';

  @override
  String get uiSyncHelp => 'Google Drive and your devices';

  @override
  String get uiClientProfiles => 'Client profiles';

  @override
  String get uiClientProfilesHelp => 'Base YAML, folder and links';

  @override
  String get uiBackupHelp => 'Save and restore your data';

  @override
  String get uiComponentUpdates => 'Updates';

  @override
  String get uiUpdatesHelp => 'New versions of the app';

  @override
  String get uiAppSettings => 'App settings';

  @override
  String get uiMyData => 'My data';

  @override
  String get uiBack => 'Back';

  @override
  String get uiSshAccess => 'SSH access';

  @override
  String get uiActivity => 'Activity history';

  @override
  String get uiActivityHelp => 'Actions from all your devices';

  @override
  String get uiServerAbout => 'About server';

  @override
  String get uiServerAboutSummary => 'Public IPs, traffic and disk space';

  @override
  String get uiNoActivity => 'No actions yet';

  @override
  String get uiServerChanges => 'Server change';

  @override
  String get uiNotConfigured => 'Not configured';

  @override
  String get uiDiskCapacity => 'Disk capacity';

  @override
  String get uiTraffic => 'Server traffic';

  @override
  String get uiTrafficReceived => 'Download';

  @override
  String get uiTrafficSent => 'Upload';

  @override
  String get uiTrafficReset => 'Reset counter';

  @override
  String get uiTrafficSinceBoot => 'Since the current server boot';

  @override
  String get uiTrafficResetHelp =>
      'The counter is saved on this device. Default-route interfaces are counted. It starts again after the server reboots.';

  @override
  String get uiDiskSpace => 'System disk space';

  @override
  String get uiDiskFree => 'Available';

  @override
  String get uiCopyAddress => 'Copy address';

  @override
  String get uiClashRefreshHint =>
      'Clients update the profile themselves, usually once a day while online.';

  @override
  String uiProfilePublishedAt(String when) {
    return 'Last published: $when';
  }

  @override
  String uiConnectionCount(int count) {
    return 'Connections: $count';
  }

  @override
  String uiTrafficSince(String time) {
    return 'Since reset on $time';
  }

  @override
  String uiDiskTotal(String size) {
    return 'Total: $size';
  }

  @override
  String get uiAddressCopied => 'IP address copied';

  @override
  String get uiServersIntro => 'Your servers and connections';

  @override
  String get uiMyServers => 'My servers';

  @override
  String get uiClientsEmptyHelp =>
      'Add a client to set up access and share a connection profile.';

  @override
  String get uiBackupExportHelp => 'Save application data to a file';

  @override
  String get uiBackupImportHelp => 'Move your data to this device';

  @override
  String get uiApplicationData => 'Application data';

  @override
  String get uiUpdatesShort => 'Updates';

  @override
  String get uiUpdatesAutomaticHelp =>
      'Look for new TunHub releases on GitHub at start and from time to time';

  @override
  String get uiUpdatesSuggestionsHelp =>
      'Show an available app update on the home screen';

  @override
  String get uiSyncAutomaticHelp => 'After each change and on return';

  @override
  String get uiPairDeviceHelp => 'Sign in to the same Google account';

  @override
  String get uiPublicProfileHelp =>
      'The profile is available by direct link. Open the client to get its QR code and link.';

  @override
  String get uiPublicationAutoHelp => 'Links stay the same after changes';

  @override
  String get uiInterfaces => 'Interfaces';

  @override
  String get uiConnections => 'Connections';

  @override
  String get uiTtSetup => 'Set up TrustTunnel';

  @override
  String uiPeerCount(int count) {
    return 'Connections: $count';
  }

  @override
  String get uiForceDeleteClient => 'Force delete';

  @override
  String uiForceDeleteWarning(String name, String servers) {
    return '“$name” will disappear from the app. Access may still work on unavailable servers ($servers). Revocation will finish when they reconnect.';
  }

  @override
  String get uiClashImport => 'Connection profile for Mihomo clients';

  @override
  String get uiConnectionSettings => 'Connection';

  @override
  String get uiAuthentication => 'Sign-in credentials';

  @override
  String get uiOtherComponents => 'Other components';

  @override
  String get uiRemoveProtocol => 'Remove protocol';

  @override
  String get uiRemoveProtocolHelp =>
      'The services and all connections for this protocol will be removed from the server, including connections created outside TunHub. Clients will lose access through this protocol.';

  @override
  String get uiRemoveVlessHelp =>
      'This removes the whole 3x-ui / Xray installation. All its inbounds, including other protocols, will stop working.';

  @override
  String get uiRemoveProtocolBusy =>
      'Wait for the current server operation to finish.';

  @override
  String get uiRemoveProtocolConnect =>
      'Connect over SSH first, then hold the protocol tile again.';

  @override
  String get uiRemoveProtocolStarted =>
      'Removal started. The result will appear in server maintenance.';

  @override
  String get uiRemoveProtocolFailed =>
      'Could not remove the protocol. Check the server state and retry.';

  @override
  String get uiRemoveProtocolConflict =>
      'The installation changed. Refresh the server and confirm a new removal plan.';

  @override
  String get uiRemoveProtocolUnsupported =>
      'This installation has a nonstandard configuration. Automatic removal is unavailable.';

  @override
  String get uiNotInstalled => 'Not installed';

  @override
  String get uiInstallProtocolHelp =>
      'Install the protocol software and its required dependencies? The app will connect to the server and start the installation.';

  @override
  String get uiInstallProtocolConnect =>
      'Connect to the server over SSH, then tap the protocol again to install it.';

  @override
  String get sshHardenBannerTitle => 'Root access is not hardened';

  @override
  String get sshHardenBannerSubtitle =>
      'Create a sudo user and disable root login.';

  @override
  String get sshHardenBannerAction => 'Secure server';

  @override
  String get sshHardenDialogTitle => 'SSH protection';

  @override
  String get sshHardenDialogDescription =>
      'Changes roll back automatically if anything fails.';

  @override
  String get sshHardenUsername => 'Username';

  @override
  String get sshHardenPort => 'SSH port';

  @override
  String get sshHardenSudoPassword => 'Password';

  @override
  String get sshHardenSudoPasswordConfirm => 'Confirm password';

  @override
  String get sshHardenPasswordMismatch => 'Passwords do not match';

  @override
  String get sshHardenPasswordRequired => 'Please enter a sudo password';

  @override
  String sshHardenFirewallWarning(int port) {
    return 'If your host has a Cloud Firewall, open port $port/TCP in it.';
  }

  @override
  String get sshHardenStartAction => 'Start hardening';

  @override
  String get sshHardenPreparing => 'Preparing and verifying configuration...';

  @override
  String get sshHardenUserCreated => 'User created and SSH keys configured...';

  @override
  String get sshHardenSudoersConfigured =>
      'Sudo privileges configured and validated...';

  @override
  String get sshHardenPortsConfigured =>
      'SSH ports configured (dual-port listening)...';

  @override
  String get sshHardenFirewallConfigured => 'Firewall (UFW) configured...';

  @override
  String get sshHardenWatchdogStarted => 'Safety watchdog started...';

  @override
  String get sshHardenTesting => 'Verifying new user connection...';

  @override
  String sshHardenTestingCountdown(String time) {
    return 'Auto-rollback in $time';
  }

  @override
  String sshHardenTestSuccess(String user, int port) {
    return 'Verification successful! User $user connected on port $port and confirmed sudo privileges.';
  }

  @override
  String sshHardenTestFailed(int port) {
    return 'Could not connect to port $port as the new user. Check your cloud firewall rules.';
  }

  @override
  String get sshHardenConfirmAction => 'Apply protection';

  @override
  String get sshHardenAbortAction => 'Roll back changes';

  @override
  String get sshHardenRetryAction => 'Retry verification';

  @override
  String get sshHardenConfirmed =>
      'SSH protection applied. The new connection and sudo access have been verified.';

  @override
  String get sshHardenAborted => 'Changes rolled back. Root access preserved.';

  @override
  String get sshHardenConflict => 'SSH configuration changed during hardening.';

  @override
  String get sshHardenInvalid => 'Invalid username or port.';

  @override
  String get sshHardenPortBusy => 'The selected port is already in use.';

  @override
  String get sshHardenFailed =>
      'Could not complete SSH protection. Check the connection and recovery status.';

  @override
  String get sshHardenRandomUser => 'Pick a random character';

  @override
  String get sshHardenRandomPassword => 'Generate random password';

  @override
  String get uiServerDataNotCached =>
      'Connect to the server once to save its data on this device.';

  @override
  String get inboundDeleteSelectionHelp =>
      'Delete the selected inbounds and their connections? Orphaned server client records will also be deleted. Clients in this app remain, and affected profiles will be updated.';

  @override
  String get inboundDeleteIncomplete =>
      'Deletion is incomplete. Check the job in server maintenance; unfinished jobs can be resumed.';

  @override
  String get diagSuspectedBlocking => 'Signs of blocking';

  @override
  String get diagConnectionLost => 'Connection lost after this IP';

  @override
  String get diagConnectionRestored => 'Connection restored';

  @override
  String get diagQueued => 'Waiting';

  @override
  String get diagNotTested => 'Not tested';

  @override
  String get diagNoIpv4 =>
      'No public IPv4 addresses available for testing (up to 64 per server).';

  @override
  String get diagTitle => 'IP diagnostics';

  @override
  String get diagBaseline => 'Checking the initial connection';

  @override
  String get diagTarget => 'Checking the address';

  @override
  String get diagControls => 'Checking control addresses';

  @override
  String get diagRecovery => 'Watching for connection recovery';

  @override
  String get diagComplete => 'Check complete';

  @override
  String get diagCancelled => 'Check stopped';

  @override
  String get diagNetworkChanged => 'Network changed — results are incomplete';

  @override
  String get diagInsufficient => 'Too few stable control addresses';

  @override
  String get diagDegraded => 'Queue stopped after connection loss';

  @override
  String get diagFailed => 'Unable to complete the check';

  @override
  String get diagInvalid =>
      'Enter up to 64 public IPs, port 1–65535, and a certificate hostname for TLS. Targets must be IP addresses, not domain names.';

  @override
  String get diagConsent =>
      'Contacting a target IP may temporarily interrupt internet access. The app will test from this device, close idle SSH connections and pause its background sync. If connectivity deteriorates, the queue stops and only controls are checked for about 3 minutes. VPNs and other apps may affect results.';

  @override
  String get diagStart => 'Start check';

  @override
  String get diagIntro =>
      'Check IP reachability and signs of temporary connection loss after contacting it. Specify a port on which the server should accept connections.';

  @override
  String get diagChooseServer => 'Choose server addresses';

  @override
  String get diagAddresses => 'IP addresses, one per line';

  @override
  String get diagPort => 'Port';

  @override
  String get diagProtocol => 'Probe method';

  @override
  String get diagSni => 'TLS hostname (SNI and certificate)';

  @override
  String get diagStop => 'Stop';

  @override
  String get diagCheck => 'Check';

  @override
  String diagCheckedAt(String at) {
    return 'Checked $at from this device';
  }

  @override
  String get diagNeverChecked => 'Not checked from this device yet';

  @override
  String get diagLegendReachable => 'Reachable';

  @override
  String get diagLegendBlocked => 'Blocking';

  @override
  String get diagLegendProblem => 'Error';

  @override
  String get diagLegendUnreachable => 'No connection';

  @override
  String get diagLegendStale => 'Outdated';

  @override
  String get diagLegendUnsupported => 'Public IPv4 only';

  @override
  String get diagBusy =>
      'Wait for current server and profile operations to finish.';

  @override
  String get diagHistoryError => 'Unable to read or save diagnostic history.';

  @override
  String get diagNetwork => 'Connection';

  @override
  String diagControlCount(int reachable, int total) {
    return 'Reachable controls: $reachable of $total';
  }

  @override
  String get diagStrong =>
      'Signs of strong blocking: after contacting the IP, connectivity to several independent control networks deteriorated in two consecutive checks.';

  @override
  String get diagRegional =>
      'Foreign control servers are unavailable while the Russian control is reachable.';

  @override
  String diagRecovered(int seconds) {
    return 'Control connectivity recovered after $seconds s. Start a new check to continue.';
  }

  @override
  String get diagNotRecovered =>
      'Normal connectivity did not recover during observation.';

  @override
  String get diagLimits =>
      'An IP may be unavailable because of a closed port, server failure or routing problem. This check does not prove RKN blocking. A successful connection only applies to the selected port and probe method.';

  @override
  String get diagControlList => 'Control addresses';

  @override
  String get diagControlHelp =>
      '14 IPv4 and 12 IPv6 addresses. Each family is checked twice before use; only stable controls are used, excluding target IPs. At least 90% reachable is normal: 9 of 10 or 13 of 14. DNS controls use TCP port 53; RIPE Atlas uses HTTP port 80. Anycast does not guarantee a foreign route.';

  @override
  String get diagHistory => 'Recent checks';

  @override
  String get diagCopyReport => 'Copy report';

  @override
  String get diagClearHistory => 'Clear history';

  @override
  String get diagInterrupted => 'Interrupted when the app closed';

  @override
  String get diagReachable => 'Connection succeeded';

  @override
  String get diagRefused => 'Connection refused: the port may be closed';

  @override
  String get diagTlsError => 'TLS or certificate error';

  @override
  String get diagProtocolError =>
      'Service response does not match the selected protocol';

  @override
  String get diagUnreachable => 'No connection: cause undetermined';

  @override
  String get diagWifi => 'Wi-Fi';

  @override
  String get diagMobile => 'Mobile network';

  @override
  String get diagSystem => 'System route';

  @override
  String get diagForeign => 'Foreign server';

  @override
  String get diagRussia => 'Russian server';

  @override
  String get diagAnycast => 'Anycast, location depends on routing';

  @override
  String get sshHardenDisableRoot => 'Disable root login';

  @override
  String get sshHardenRecoveryFailed =>
      'Recovery could not be verified. Keep the saved access details and retry rollback.';

  @override
  String get sshHardenSudoRequired =>
      'The new account must require a password for sudo.';

  @override
  String get sshHardenStorageFailed =>
      'Could not save the access details. The server transition has not been committed.';

  @override
  String get vpnAdopt => 'Manage client access';

  @override
  String get vpnAdoptWarning =>
      'TunHub will manage access for its clients. Existing settings and users will be preserved.';

  @override
  String get vpnAdopting => 'Waiting for management to be confirmed';

  @override
  String get vpnAdoptUnsupported =>
      'This connection cannot be imported with its current settings. No server settings were changed.';

  @override
  String get vpnAdoptConflict =>
      'The connection has changed or is already managed. Refresh its state and try again.';

  @override
  String get vpnAdoptFailed =>
      'Client management could not be confirmed. Check the operation status before retrying.';

  @override
  String get templateCoreChecking => 'Mihomo is checking the file…';

  @override
  String get templateCoreValid => 'Mihomo accepted the base configuration.';

  @override
  String get templateCoreRejected =>
      'Mihomo found an error in the file. The current base configuration was kept.';

  @override
  String get templateCoreProviderRejected =>
      'Mihomo could not read a rule set from the file. The current base configuration was kept.';

  @override
  String get templateCoreIncomplete =>
      'The file was added, but Mihomo checked it only partially: rule sets or other external files were unavailable.';

  @override
  String get templateCoreInputLimit =>
      'The file was added without a full check: it exceeds the core check limit.';

  @override
  String get templateCoreUnavailable =>
      'The file was added without a core check: Mihomo could not start.';

  @override
  String get connectionCheck => 'Check connection';

  @override
  String get connectionCheckAll => 'Check all';

  @override
  String get connectionTargetsFailed =>
      'Could not read the list of connections to check. Refresh the server and try again.';

  @override
  String get connectionStop => 'Stop check';

  @override
  String get connectionReconfigure => 'Reconfigure';

  @override
  String get connectionChecking => 'Checking connection…';

  @override
  String get connectionWorking => 'Connected · TCP and UDP';

  @override
  String get connectionFailed => 'Connection failed. Review the settings.';

  @override
  String get connectionUdpOnly =>
      'TCP works; UDP DNS through the server did not answer.';

  @override
  String get connectionEndpointUnreachable =>
      'The server address does not answer from this network right now. If other sites open, the provider may be limiting access to this address, sometimes only for a while. Try again later or from another network; if it lasts, move the protocol to another server address.';

  @override
  String get connectionStepControls =>
      'Stopped at the control destinations: this network does not reach them directly.';

  @override
  String get connectionStepEndpoint =>
      'Stopped at the server address: the device did not reach the server port.';

  @override
  String get connectionStepHandshake =>
      'Stopped at the handshake with the server (REALITY, TLS or VLESS).';

  @override
  String get connectionStepTransfer =>
      'Stopped at the 100 KB transfer: the connection opened and was cut.';

  @override
  String get connectionStepUdp =>
      'Likely causes: the server\'s network does not let UDP to port 53 of public DNS out, or a new connection on a mobile network was too slow. The connection settings do not fix this.';

  @override
  String get connectionRetrySoon =>
      'The server may still be starting the connection: it is checked once more in about 20 s.';

  @override
  String get connectionMaybeLimited =>
      'Probably the provider\'s temporary limit, not a setup error: the server address answers from this network, but the VPN connection is not set up. Such a limit has passed by itself within minutes. SSH and the rest of the internet keep working.';

  @override
  String connectionLimitRetryAt(String time) {
    return 'It is checked once more at about $time.';
  }

  @override
  String get connectionMaybeLimitedAfterChecks =>
      'Probably the provider\'s temporary limit, not a setup error: this server was checked from this network several times within minutes, and after such a series the provider may limit VPN to it for a while. SSH and the rest of the internet keep working. Check again later or from another network.';

  @override
  String connectionLimitWindowWait(String time) {
    return 'A manual check is better after $time: every check from this network may make the limit last longer.';
  }

  @override
  String get connectionMaybeBlocked =>
      'Probably the provider\'s temporary limit, not a setup error: an SNI search for this server ran from here just now, and after it the provider may limit VPN to the server from this network for about 15 minutes. SSH and the rest of the internet keep working. Check again later or from another network.';

  @override
  String get connectionCancelled => 'Check stopped';

  @override
  String get connectionVpnActive =>
      'Turn off this device’s VPN to check the connection';

  @override
  String get connectionNetworkChanged =>
      'Network changed. Run the check again.';

  @override
  String get connectionNetworkProblem =>
      'Network or test destinations unavailable. Try again later.';

  @override
  String get connectionRouteUnsupported =>
      'This route cannot yet be checked from this device';

  @override
  String get connectionAccessRequired =>
      'Server access is needed to check this connection';

  @override
  String get connectionCleanupPending =>
      'Check interrupted. The server will remove temporary access automatically.';

  @override
  String get connectionChanged =>
      'Connection settings changed during the check. Run it again.';

  @override
  String get connectionCoreUnavailable =>
      'Could not run the Mihomo check. Try again.';

  @override
  String get connectionUnsupported =>
      'Mihomo cannot check this connection configuration.';

  @override
  String get connectionBusy =>
      'The server or check service is busy. Try again in a moment.';

  @override
  String get connectionTimeout =>
      'Connection check timed out. Verify server and port availability.';

  @override
  String get connectionNotTested => 'Not tested';

  @override
  String connectionProgress(int done, int total, int skipped) {
    return 'Checked: $done of $total. Skipped: $skipped.';
  }

  @override
  String get xrayUpgradeTitle => 'Xray core update';

  @override
  String get xrayUpgradeBaseline => 'Checking connections before updating…';

  @override
  String get xrayUpgradePreparing => 'Preparing recovery and updating Xray…';

  @override
  String get xrayUpgradeComparison => 'Comparing connections after updating…';

  @override
  String get xrayUpgradeCommitted =>
      'Xray updated. HTTPS and UDP work on all tested inbounds.';

  @override
  String get xrayUpgradeRestored =>
      'The previous core was restored. Results of connection rechecks are below.';

  @override
  String get xrayUpgradeUnchanged => 'The update did not start.';

  @override
  String get xrayUpgradePending =>
      'Waiting for the server to confirm recovery. Rollback continues independently of the app.';

  @override
  String get xrayUpgradeCoverage =>
      'Every enabled inbound needs successful HTTPS and UDP checks. Up to 8 VLESS inbounds are supported per run; unavailable or unsupported connections are not skipped.';

  @override
  String get xrayUpgradeLayout =>
      'Updating requires a supported 3x-ui 3.7/3.8 installation on Ubuntu x64 and an earlier Xray version.';

  @override
  String get xrayUpgradeProblem =>
      'The check did not finish. Review the connection results and retry when connectivity is restored.';

  @override
  String get xrayUpgradeConflict =>
      'The server state changed. External edits were preserved; check the server before retrying.';

  @override
  String get xrayUpgradePanelApi =>
      'After the Xray restart the app could not sign in to 3x-ui or read the same inbounds. The core was not confirmed and the server returns the previous version.';

  @override
  String get xrayUpgradePrerelease => 'Pre-release';

  @override
  String get xrayUpgradeNoStable =>
      'No verified stable Xray update is available.';

  @override
  String get xrayUpgradeBefore => 'Before';

  @override
  String get xrayUpgradeAfter => 'After';

  @override
  String get xrayUpgradeRecovery => 'After rollback';

  @override
  String connectionCheckFailureKind(String failure, String seconds) {
    return 'Failure: $failure, $seconds s';
  }

  @override
  String connectionCheckEndpoint(String endpoint) {
    return 'server address: $endpoint';
  }

  @override
  String connectionCheckAttempts(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count attempts',
      one: '$count attempt',
    );
    return '$_temp0';
  }

  @override
  String get xrayUpgradeDisabled => 'Disabled — not tested';

  @override
  String get xrayUpgradeNotTested => 'Not tested';

  @override
  String get xrayUpgradeDigest =>
      'The downloaded Xray archive does not match the published checksum. The core was not changed.';

  @override
  String get xrayUpgradeConfig =>
      'The new Xray rejected the current configuration in a test run. The core was not changed.';

  @override
  String get xrayUpgradeTimeout =>
      'The server did not finish the update in time. The core was not changed or was restored.';

  @override
  String get xrayUpgradeRestart =>
      'Xray did not start with the new version. The server restores the previous core.';

  @override
  String get xrayUpgradeBusy =>
      'Another Xray update is still running on this server.';

  @override
  String technicalCode(String code) {
    return 'Code: $code';
  }

  @override
  String get xrayUpgradeAttention =>
      'Recovery is not confirmed. Check the Xray service and binary changes on the server; the backup is retained.';

  @override
  String get serverReboot => 'Restart server';

  @override
  String get serverRebootConfirm =>
      'Restart the server? SSH and VPN connections will be interrupted briefly.';

  @override
  String get serverRebootWaiting =>
      'The server is restarting. Waiting for it to reconnect…';

  @override
  String get serverRebootDone => 'Server restart confirmed.';

  @override
  String get serverRebootFailed =>
      'The restart is not confirmed yet. Reconnect to check its status.';

  @override
  String get egressTitle => 'Internet egress';

  @override
  String get egressUnknown => 'Egress has not been checked';

  @override
  String get egressDirect => 'Direct';

  @override
  String get egressConfigure => 'Configure';

  @override
  String get egressInstallPanel => 'Install 3x-ui';

  @override
  String get egressViaServer => 'Through another server';

  @override
  String get egressSource => 'Connection source';

  @override
  String get egressLink => 'VLESS link';

  @override
  String get egressCatalog => 'Choose from servers';

  @override
  String get egressTarget => 'Exit server';

  @override
  String get egressAddress => 'Address reachable from this server';

  @override
  String get egressPort => 'External VLESS port';

  @override
  String get egressServiceAccess =>
      'Applying creates a separate access credential for this server.';

  @override
  String get egressReveal => 'Show or hide link';

  @override
  String get egressPaste => 'Paste';

  @override
  String get egressAdvanced => 'Advanced';

  @override
  String get egressSocksPort => 'Local SOCKS port';

  @override
  String get egressSocksHelp =>
      '127.0.0.1. Disable egress before changing the port.';

  @override
  String get egressRulesHelp =>
      'TCP/UDP are routed through VLESS. Existing Xray rules keep priority. There is no automatic direct fallback if the exit is unavailable.';

  @override
  String get egressApply => 'Apply';

  @override
  String get egressPanelRequired =>
      'Shared egress requires 3x-ui on this server.';

  @override
  String get egressInvalid =>
      'Check the VLESS link and connection settings. Unsupported options cannot be applied.';

  @override
  String get egressUnsupported =>
      'An unsupported configuration was found. Settings were not changed.';

  @override
  String get egressSourceUnreachable =>
      'Could not read the panel of the selected server. Check the connection and try again.';

  @override
  String get egressNoInbound =>
      'The selected server has no enabled VLESS inbound. Create one or paste a link.';

  @override
  String get egressNamespace =>
      'AmneziaWG in a separate Docker network is not supported yet. Shared egress requires host networking or a native installation.';

  @override
  String get settingsChangedRetry =>
      'Settings have changed. Refresh and try again.';

  @override
  String get egressPortBusy =>
      'The local port is unavailable. Choose another port or automatic selection.';

  @override
  String get egressLoop =>
      'The exit points to this server. Choose a different server.';

  @override
  String get egressConfigFailed =>
      'Xray or TrustTunnel rejected the settings. Check the recovery result.';

  @override
  String get egressNetwork =>
      'Could not configure AmneziaWG client routes. iproute2, iptables and TPROXY are required.';

  @override
  String get egressProbeFailed =>
      'TCP or UDP through the exit server failed. Check the VLESS credential and network.';

  @override
  String get egressRollbackFailed =>
      'Automatic recovery is incomplete. Review the server settings.';

  @override
  String get egressFollowStale =>
      'The inbound this exit goes through has changed, and the exit could not be updated automatically.';

  @override
  String get egressFollowUpdate => 'Update exit';

  @override
  String get egressFollowUnreachable =>
      'Could not connect to the exit server or to the server with the inbound.';

  @override
  String get egressFollowMissing =>
      'The inbound this exit went through is gone. Set up the exit again.';

  @override
  String egressFollowBehind(String server) {
    return 'Internet egress of $server goes through an inbound of this server and was not updated after it changed.';
  }

  @override
  String get egressFailed =>
      'Could not configure egress. See the operation history for details.';

  @override
  String get egressPreparing => 'Checking the exit connection';

  @override
  String get egressApplying => 'Configuring client egress';

  @override
  String get egressChecking => 'Checking applied settings';

  @override
  String get egressDisableFirst =>
      'Disable egress through another server before removing 3x-ui.';

  @override
  String get egressTtInherited =>
      'Client egress is enabled in the server settings. TrustTunnel uses it automatically.';

  @override
  String get vpnIndividualTemplate => 'Individual base config';

  @override
  String get vpnIndividualTemplateHelp =>
      'Use a separate YAML file for this client.';

  @override
  String get vpnSharedTemplateHelp =>
      'Use the shared base config from settings.';

  @override
  String get vpnIndividualTemplateRequired =>
      'Select a YAML file for this client.';

  @override
  String get catalogForgetServerJumpWarning =>
      'SSH jump references to these servers will be removed from other saved connections. Choose a new SSH route for those servers afterwards.';

  @override
  String get versionsChoose => 'Versions';

  @override
  String versionsTitle(Object name) {
    return 'Versions · $name';
  }

  @override
  String get versionsLoading => 'Loading versions…';

  @override
  String get versionsFailed =>
      'Could not load versions. Check the connection and try again.';

  @override
  String versionsInstalled(Object version) {
    return 'installed $version';
  }

  @override
  String get versionsNothing => 'No other versions.';

  @override
  String get versionsVerified => 'verified';

  @override
  String get versionsPreview => 'beta';

  @override
  String get versionsPreviewWarning => 'This is a beta and may have bugs.';

  @override
  String get versionsPrevious => 'previous version';

  @override
  String get versionsInstall => 'Install';

  @override
  String get versionsRestore => 'Go back';

  @override
  String versionsInstallTitle(Object name, Object version) {
    return 'Install $name $version?';
  }

  @override
  String versionsRestoreTitle(Object name, Object version) {
    return 'Go back to $name $version?';
  }

  @override
  String versionsChange(Object from, Object to) {
    return 'Now: $from → $to.';
  }

  @override
  String get versionsPanelCarriesXray =>
      'Xray changes together with the panel.';

  @override
  String versionsPanelRestoresXray(Object version) {
    return 'Xray $version comes back together with the panel.';
  }

  @override
  String get versionsSafety =>
      'Inbounds, clients and settings are kept. If the connection check does not pass within 5 minutes, the server returns the current version.';

  @override
  String get versionsAssetMissing =>
      'This release has no file for this server. Choose another version.';

  @override
  String get versionsAwgBuild =>
      'AmneziaWG takes several minutes to build on the server.';

  @override
  String get versionsSafetyInstaller =>
      'Keys and settings are kept. If connections get worse or the check does not pass within 5 minutes, the server returns the current version.';

  @override
  String get versionsXraySafety =>
      'Connections and the 3x-ui sign-in are checked before and after the switch. If the check does not pass within 5 minutes, the server returns the current version. Inbounds, clients and settings are kept.';

  @override
  String get versionsXrayUnavailable =>
      'Xray changes only with a connection check, which is not available right now. Try again later.';

  @override
  String get uiOperationRunning => 'In progress…';

  @override
  String get uiOperationQueued => 'Queued';

  @override
  String get vpnMissingOnServer =>
      'Not on the server yet. The app sends it by itself.';

  @override
  String get vpnNotSent => 'Not sent to the server yet.';

  @override
  String vpnMissingNotice(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count connections from the app are not on this server yet. The app sends them by itself; if that did not work, send them again.',
      one:
          '1 connection from the app is not on this server yet. The app sends it by itself; if that did not work, send it again.',
    );
    return '$_temp0';
  }

  @override
  String get vpnSendToServer => 'Send to server';

  @override
  String get vpnTargetSaveTitle => 'Save with this target?';

  @override
  String get vpnTargetFailedHelp =>
      'The target did not pass the check from the server (the result is in the form). Clients will not be able to connect through this inbound, and every change to it waits up to 30 seconds on the server.';

  @override
  String get vpnTargetUncheckedHelp =>
      'The target could not be checked from the server. If it does not answer over TLS, clients will not be able to connect through this inbound.';

  @override
  String get vpnSaveAnyway => 'Save anyway';

  @override
  String vpnMissingNoticeBlocked(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other:
          '$count connections from the app are not on this server yet, and the app cannot send them by itself.',
      one:
          '1 connection from the app is not on this server yet, and the app cannot send it by itself.',
    );
    return '$_temp0';
  }

  @override
  String get vpnMissingOnServerBlocked =>
      'Not on the server yet. The app cannot send it by itself.';

  @override
  String get vpnServerUnknown =>
      'This server is not in the app\'s server list yet. Open the server list and send again.';

  @override
  String get vpnNotPlanned =>
      'The app could not prepare the send to this server. Send again.';

  @override
  String get vpnPaused =>
      'Sending to this server was stopped. Send again with the button.';

  @override
  String get ttIssueWaiting =>
      'The server is busy with another operation. Issuing becomes available when it finishes.';

  @override
  String get vpnDelete => 'Delete';

  @override
  String get awgDelete => 'Delete AmneziaWG interface';

  @override
  String get awgDeleteHelp =>
      'The next plan removes this AmneziaWG interface and its client keys on the server. Clients in this app remain.';

  @override
  String get ttDelete => 'Delete TrustTunnel endpoint';

  @override
  String get ttDeleteHelp =>
      'The next plan removes this TrustTunnel endpoint and its client credentials on the server. Clients in this app remain.';

  @override
  String get xrayUpgradeStopTitle => 'Stop the Xray upgrade?';

  @override
  String get xrayUpgradeStopHelp =>
      'The server aborts the upgrade and restores the previous core. Connections are checked again.';

  @override
  String get uiProtocolActions => 'Protocol actions';

  @override
  String get uiBusySync => 'Profiles are being synced and published';

  @override
  String get uiBusyChanges => 'Wait for the current change to finish';

  @override
  String get uiBusyServerOperation => 'The server is running another operation';

  @override
  String get uiBusyConnecting => 'Connecting to the server';

  @override
  String get uiNeedsConnection => 'Not connected to the server';

  @override
  String get uiBusyLoading => 'Loading data…';

  @override
  String get uiBusySaving => 'Saving…';

  @override
  String get uiBusyDeleting => 'Deleting…';

  @override
  String get uiBusyCheckingUpdates => 'Checking for updates…';

  @override
  String get startupLoading => 'Loading';

  @override
  String get startupSyncing => 'Syncing';

  @override
  String get uiNeedsFirstConnect => 'Connect to the server to confirm its key';

  @override
  String get serverBusyRequest => 'Contacting the server…';

  @override
  String get serverBusyApplying => 'Applying changes…';

  @override
  String get serverBusyAfterConnect =>
      'Actions on this page will run once connected';

  @override
  String get uiApply => 'Apply';

  @override
  String get inboundDeleteReadFailed =>
      'The selected inbounds could not be read on the server. Nothing was deleted; try again after refreshing the list.';

  @override
  String get egressInbound => 'VLESS inbound';

  @override
  String inventoryPartialList(Object items) {
    return 'Some checks were incomplete: $items';
  }

  @override
  String inventoryVersionUnknownReason(Object reason) {
    return 'Version unknown: $reason';
  }

  @override
  String xrayUpgradeProblemAfter(Object reason) {
    return '$reason The check did not finish. Review the connection results and retry when connectivity is restored.';
  }

  @override
  String uiClientAccessFor(Object name) {
    return 'Access for $name';
  }

  @override
  String get aptDiskFull =>
      'Not enough free disk space on the server for APT (/, /boot or the package cache). Free up space, then try again.';

  @override
  String get aptMemoryLow =>
      'Not enough free memory on the server for APT. Stop heavy processes or add memory, then try again.';

  @override
  String get aptLockBusy =>
      'Another package manager process (for example, automatic Ubuntu updates) holds the APT lock. Wait for it to finish, then try again.';

  @override
  String get aptDpkgInterrupted =>
      'A previous package installation was interrupted. Run sudo dpkg --configure -a on the server, then try again.';

  @override
  String get runnerUpgradeDiskFull =>
      'Not enough free disk space for the update';

  @override
  String get runnerUpgradeMemoryLow => 'Not enough free memory for the update';

  @override
  String get runnerUpgradeNotInstalled =>
      'The component is not installed on the server';

  @override
  String get runnerUpgradeInvalidComponent =>
      'This component cannot be updated this way';

  @override
  String get runnerUpgradeBinaryNotFound =>
      'The package does not contain the expected program file';

  @override
  String get runnerUpgradeArchitectureMismatch =>
      'The package is built for a different server architecture';

  @override
  String get runnerUpgradeRollbackFailed =>
      'Rollback failed: the previous version was not restored. Check the server';

  @override
  String get softwareAwgDockerUpdate =>
      'AmneziaWG runs in Docker: update the container image yourself.';

  @override
  String get relayTitle => 'Direct exit for servers';

  @override
  String get relayHelp =>
      'Traffic of this inbound leaves the server directly, bypassing the internet egress. For your own servers, not for clients.';

  @override
  String get relayEgressOff =>
      'Internet egress is not set up now, so traffic already goes direct. The setting takes effect once egress is enabled.';

  @override
  String get relayClientFacing =>
      'This inbound is assigned to clients. Switch it to “Internal use” first.';

  @override
  String get relayMakeInternalNotice =>
      'Turning it on switches this inbound to “Internal use”: its clients lose access.';

  @override
  String get relayMakeInternalTitle => 'Switch to “Internal use”?';

  @override
  String get relayMakeInternalHelp =>
      'Clients of this inbound lose access: it leaves their profiles and their TunHub access is revoked. Then the direct exit for servers is turned on.';

  @override
  String get relayMakeInternalConfirm => 'Switch and turn on';

  @override
  String get relayInboundDisabled =>
      'Enable the inbound to set up the direct exit.';

  @override
  String get relayBadge => 'Direct exit';

  @override
  String get relayStaleBadge => 'Direct exit not in effect';

  @override
  String get relayStale =>
      'The inbound settings changed in 3x-ui, so the direct exit is not in effect now. Apply it again.';

  @override
  String get relayApplyAgain => 'Apply again';

  @override
  String get relayLink => 'Link';

  @override
  String get relayLinkTitle => 'Link for servers';

  @override
  String get relayLinkHelp =>
      'Service access for your own servers. Do not give this link to clients. To change the link, turn the direct exit off and on again.';

  @override
  String get relayLinkHidden => 'Link hidden';

  @override
  String get relayShow => 'Show';

  @override
  String get relayHide => 'Hide';

  @override
  String get relayCopy => 'Copy link';

  @override
  String get relayCopyFailed => 'Could not copy the link.';

  @override
  String relayDirectCount(num count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Direct: $count inbounds',
      one: 'Direct: $count inbound',
    );
    return '$_temp0';
  }

  @override
  String get relayInternalLocked =>
      'Turn off the direct exit for servers first';

  @override
  String get relayStateFailed =>
      'Could not read the direct exit state. The last known state is shown.';

  @override
  String get relayPreparing => 'Checking the direct exit settings';

  @override
  String get relayApplying => 'Configuring the direct exit';

  @override
  String get relayUnsupported =>
      'This inbound cannot be a direct exit: an enabled 3x-ui VLESS inbound is required.';

  @override
  String get relayClientInbound =>
      'This inbound is assigned to clients. Switch it to “Internal use”, apply, and try again.';

  @override
  String get relayConfigFailed =>
      'Xray rejected the routing settings. Nothing was changed.';

  @override
  String get relayDisableFirst =>
      'The direct exit for servers is on for this inbound. Turn it off first.';

  @override
  String get relayMissing =>
      'The inbound or its service access was not found on the server. Refresh the list.';

  @override
  String get relayFailed =>
      'Could not configure the direct exit. See the operation history for details.';

  @override
  String get vpnNotConnected =>
      'Not connected. The changes will be applied after connecting.';

  @override
  String opsRemoving(String names) {
    return 'Removing $names';
  }

  @override
  String get opsApplying => 'Applying changes on servers';

  @override
  String get opsWaitingConnection => 'Waiting for a connection to the server';

  @override
  String opsMoreServers(String servers, int count) {
    return '$servers and $count more';
  }

  @override
  String get opsOpenServer => 'Open server';

  @override
  String get opsContinueHere => 'Continue here';

  @override
  String get opsDetailsTitle => 'Server changes';

  @override
  String opsRemovalOf(String name) {
    return 'Revoke access · $name';
  }

  @override
  String get uiRecentActivity => 'Recent activity';

  @override
  String get uiViewAll => 'View all';

  @override
  String get uiActivityToday => 'Today';

  @override
  String get uiActivityYesterday => 'Yesterday';

  @override
  String get uiActivityEarlier => 'Earlier';

  @override
  String uiActivityStep(int current, int total) {
    return 'Step $current of $total';
  }

  @override
  String get uiActivitySteps => 'Steps';

  @override
  String get uiActivityStepsUnavailable =>
      'The full list of steps could not be loaded. The last step is shown.';

  @override
  String get uiTechnicalDetails => 'Technical details';

  @override
  String get uiActivityJobId => 'Job ID';

  @override
  String get activityApply => 'Apply configuration';

  @override
  String get activityInstall => 'Install';

  @override
  String get activityUpdate => 'Update';

  @override
  String get activityEditExisting => 'Edit existing setup';

  @override
  String get activityCertificate => 'Certificate';

  @override
  String get activityComponents => 'Components';

  @override
  String get activityEditInbound => 'Edit inbound';

  @override
  String get activityRemoveInbound => 'Remove inbound';

  @override
  String get activityServerAccess => 'Access for another server';

  @override
  String get activityCheck => 'Check for updates';

  @override
  String get activitySshHarden => 'SSH hardening';

  @override
  String get activityDiagnostic => 'Server check';

  @override
  String get serviceModeTitle => 'Service mode';

  @override
  String get serviceModeHelp =>
      'Removes proxies from client profiles and pauses new clients while you test or repair.';

  @override
  String serviceModeSince(String time) {
    return 'On since $time';
  }

  @override
  String get serviceModeReturningBadge => 'Returning';

  @override
  String get serviceModeReturning =>
      'Returning: the server is getting the current client accesses. It comes back to profiles once the server confirms them.';

  @override
  String get serviceModeReturnStalled => 'The return is not finished';

  @override
  String get serviceModeRetry => 'Retry';

  @override
  String get serviceModeEnter => 'Turn on';

  @override
  String get serviceModeExit => 'Turn off';

  @override
  String get serviceModeCancelExit => 'Cancel the return';

  @override
  String get serviceModeEnterTitle => 'Turn on service mode?';

  @override
  String serviceModeEnterIntro(String server) {
    return '$server keeps running, and client accesses stay on it for the way back.';
  }

  @override
  String get serviceModeEnterProfiles =>
      'Its proxies leave client profiles: the next publication goes without them.';

  @override
  String get serviceModeEnterPublication =>
      'Publication no longer waits for this server.';

  @override
  String get serviceModeEnterNewClients =>
      'New clients are not added to it. Protocols change at once; each gets a test client and link for checks.';

  @override
  String get serviceModeEnterRevocations =>
      'Disabling and deleting clients still applies on it whenever it is reachable.';

  @override
  String get serviceModeEnterEgress =>
      'Other servers leave to the internet through this one (relay or internal inbound). Service mode does not switch them: if this server stops, their clients lose internet access.';

  @override
  String get serviceModeEnterEgressUnknown =>
      'If other servers leave to the internet through this one, service mode does not switch them.';

  @override
  String get serviceModeExitTitle => 'Turn off service mode?';

  @override
  String serviceModeExitClients(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'By the server\'s last data, $count clients will be added to it.',
      one: 'By the server\'s last data, 1 client will be added to it.',
      zero: 'By the server\'s last data, no new clients will be added to it.',
    );
    return '$_temp0';
  }

  @override
  String get serviceModeExitHelp =>
      'The server gets the current client accesses first. It returns to client profiles only after it confirms them; until then it stays out of them, as now.';

  @override
  String serviceAccessWaiting(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: 'Access changes for $count clients wait for this server.',
      one: 'An access change for 1 client waits for this server.',
    );
    return '$_temp0';
  }

  @override
  String get serviceAccessWaitingHelp =>
      'Changes are sent automatically once the server is reachable.';

  @override
  String get serviceAccessSendNow => 'Send now';

  @override
  String get serviceModeHeld => 'Changes wait for servers in service mode';

  @override
  String get serviceTestLink => 'Test link';

  @override
  String get serviceTestLinkHelp =>
      'Access of the service mode test client: import it into a client app and check the connection. When the server leaves the mode, the test client is removed from it and the link stops working.';

  @override
  String get serviceTestLinkVless =>
      'A vless:// link for v2rayNG, Hiddify, NekoBox and similar apps.';

  @override
  String get serviceTestLinkAwg =>
      'An AmneziaWG config: paste the text or scan the QR code in the AmneziaWG or AmneziaVPN app.';

  @override
  String get serviceTestLinkTt => 'A tt:// link for the TrustTunnel app.';

  @override
  String get serviceTestLinkPending =>
      'The test client is not on the server yet. The link appears here once the server confirms it.';

  @override
  String get serviceTestLinkUnsupported =>
      'These resource settings have no standard link. You can still check the connection in the app.';

  @override
  String get serviceTestLinkGone =>
      'The server is not in service mode: there is no test client.';

  @override
  String get linkQr => 'Link QR code';

  @override
  String get serviceTestCopyConfig => 'Copy config';

  @override
  String get trafficTitle => 'Traffic';

  @override
  String get trafficAllTime => 'All time';

  @override
  String get trafficDownloaded => 'Downloaded';

  @override
  String get trafficUploaded => 'Uploaded';

  @override
  String get trafficByMonth => 'By month';

  @override
  String get trafficChartHint => 'Tap or drag across the chart to pick a month';

  @override
  String get trafficByServer => 'By server';

  @override
  String trafficBarLabel(String month, String down, String up) {
    return '$month: downloaded $down, uploaded $up';
  }

  @override
  String get trafficIssueOutdated =>
      'Update the runner on this server to count traffic';

  @override
  String get trafficIssueFailed => 'Could not read now';

  @override
  String get trafficStateOff => 'Per-client statistics are off on this server';

  @override
  String get trafficStateUnavailable => 'Counters are unavailable right now';

  @override
  String get trafficPrivacy =>
      'Only volumes are counted on the servers; connections and sites are not recorded.';

  @override
  String get trafficRefresh => 'Read again from the servers';

  @override
  String get trafficCollapse => 'Collapse';

  @override
  String get uiAccountActions => 'Account actions';

  @override
  String get uiSyncNow => 'Sync now';

  @override
  String todayAt(String time) {
    return 'Today, $time';
  }

  @override
  String get uiPairDeviceNote =>
      'To use another device, sign in there with the same Google account.';

  @override
  String get templateLoadedTitle => 'YAML loaded';

  @override
  String get templateUsedForProfiles => 'The basis of every client profile';

  @override
  String get templateChooseHelp => 'A Mihomo YAML file';

  @override
  String get templateReplace => 'Replace';

  @override
  String get templateDefaultTitle => 'TunHub default config';

  @override
  String get templateReset => 'Reset to the default config';

  @override
  String get templateResetHelp =>
      'Replace your file with the config built into TunHub';

  @override
  String get templateResetTitle => 'Reset the base config?';

  @override
  String get templateResetMessage =>
      'Your file will be replaced with the TunHub default config, and client profiles will be built from it. Keep a copy of your file if you still need it.';

  @override
  String get templateResetConfirm => 'Reset';

  @override
  String get publicationDriveTitle => 'Publication in Google Drive';

  @override
  String get publicationFolderRowHelp => 'Profiles folder';

  @override
  String get publicationOpenDrive => 'Open in Google Drive';

  @override
  String get publicationOpenFailed => 'Could not open Google Drive.';

  @override
  String get publicationRename => 'Rename folder';

  @override
  String get publicationFolderName => 'Folder name';

  @override
  String get publicationRenameHelp => 'Profile links do not change.';

  @override
  String get publicationFolderNameInvalid =>
      'Enter a name without line breaks, up to 100 characters.';

  @override
  String get appUpdateSection => 'App';

  @override
  String appUpdateUpToDate(String version) {
    return '$version · the latest version is installed';
  }

  @override
  String appUpdateInstalledVersion(String version) {
    return '$version · installed';
  }

  @override
  String appUpdateVersions(String current, String next, String size) {
    return '$current → $next · $size';
  }

  @override
  String appUpdateMegabytes(String value) {
    return '$value MB';
  }

  @override
  String appUpdateWhatsNew(String version) {
    return 'What\'s new in $version';
  }

  @override
  String get appUpdateSkip => 'Skip this version';

  @override
  String get appUpdateUpdate => 'Update';

  @override
  String appUpdateDownloadingStep(String received, String total) {
    return 'Downloading · $received of $total';
  }

  @override
  String get appUpdateStop => 'Stop';

  @override
  String get appUpdateVerifyingStep => 'Checking the signature and checksum…';

  @override
  String appUpdateReadyStep(String version) {
    return '$version is downloaded and verified.';
  }

  @override
  String get appUpdateHowAndroid =>
      'The Android installer opens. TunHub starts again after the install.';

  @override
  String get appUpdateHowWindows =>
      'The Windows installer runs. TunHub closes and opens again after the install.';

  @override
  String get appUpdateHowAppImage =>
      'The AppImage file is replaced, then TunHub restarts.';

  @override
  String get appUpdateHowTarball =>
      'The files in the app folder are replaced, then TunHub restarts.';

  @override
  String get appUpdateHowPortable =>
      'Replace the files in the app folder with the downloaded archive yourself.';

  @override
  String get appUpdateRestartWarning =>
      'TunHub closes for the restart: running Mihomo checks stop and can be repeated afterwards.';

  @override
  String get appUpdateLater => 'Later';

  @override
  String get appUpdateInstall => 'Install';

  @override
  String get appUpdateInstallRestart => 'Install and restart';

  @override
  String get appUpdateRestart => 'Restart';

  @override
  String get appUpdateShowFile => 'Show file';

  @override
  String get appUpdateInstalling => 'Installing…';

  @override
  String get appUpdateRetry => 'Retry';

  @override
  String get appUpdateDownloadAgain => 'Download again';

  @override
  String get appUpdatePermissionTitle => 'Allow installs';

  @override
  String get appUpdatePermission =>
      'Android asks once to allow TunHub to install apps.';

  @override
  String get appUpdatePermissionStep1 => 'Tap “Open settings”.';

  @override
  String get appUpdatePermissionStep2 => 'Turn on “Allow from this source”.';

  @override
  String get appUpdatePermissionStep3 =>
      'Return to TunHub and tap “Install” again.';

  @override
  String get appUpdatePermissionWaiting => 'Waiting for the Android permission';

  @override
  String get appUpdateOpenSettings => 'Open settings';

  @override
  String appUpdateAvailableTitle(String version) {
    return 'Version $version is available';
  }

  @override
  String appUpdateBannerText(String current, String size) {
    return 'Now $current · $size';
  }

  @override
  String get appUpdateMore => 'Details';

  @override
  String appUpdateDownloadingTitle(String version, String percent) {
    return 'Downloading $version · $percent %';
  }

  @override
  String get appUpdateVerifyingTitle => 'Checking the update';

  @override
  String appUpdateReadyTitle(String version) {
    return 'Update $version is ready';
  }

  @override
  String get appUpdateReleasePage => 'Release page';

  @override
  String get appUpdateNotifyOnly =>
      'This installation cannot be updated from the app. Download the new version from the release page.';

  @override
  String get appUpdateMandatory =>
      'This version is no longer supported: update the app.';

  @override
  String get appUpdateUnavailable => 'Updates are not available in this build.';

  @override
  String get appUpdateChecking => 'Checking for a new version…';

  @override
  String get appUpdateDetails => 'Details';

  @override
  String get appUpdateDetailCode => 'Error code';

  @override
  String get appUpdateDetailBuild => 'Build';

  @override
  String get appUpdateDetailFile => 'File';

  @override
  String get appUpdateDetailChecksum => 'SHA-256';

  @override
  String get appUpdateErrorVerificationTitle =>
      'The update failed verification';

  @override
  String get appUpdateErrorVerification =>
      'The signature or checksum did not match the manifest. The downloaded file is removed; the installed version is unchanged.';

  @override
  String get appUpdateErrorNetwork =>
      'Could not reach GitHub. Try again later.';

  @override
  String get appUpdateErrorNetworkTitle => 'Download interrupted';

  @override
  String get appUpdateErrorStorage =>
      'Could not save the update file. Check free space and try again.';

  @override
  String get appUpdateErrorCoreBusy =>
      'A Mihomo check is still running. Wait for it to finish and install again.';

  @override
  String get appUpdateErrorInstall =>
      'The update could not be installed. The installed version is unchanged.';

  @override
  String get appUpdateStartFailedTitle => 'The update did not take effect';

  @override
  String get appUpdateStartFailed =>
      'The new version did not install or did not start, so the previous one is running. You can try again or install the update manually from the release page.';

  @override
  String get appUpdateErrorAborted => 'The installation was cancelled.';

  @override
  String get appUpdateErrorPermission =>
      'Installing apps is not allowed for TunHub.';

  @override
  String get uiAbout => 'About';

  @override
  String get uiAboutHelp => 'Version, licenses, source code';

  @override
  String get aboutPurposeTitle => 'Purpose';

  @override
  String get aboutPurpose =>
      'TunHub is an educational tool for administering your own servers and learning about network protocols. It is not a VPN service: the app provides no servers and no access to any network or resource. You are responsible for complying with the laws of your country and of the country where your server is located. The software is provided as is, without warranty.';

  @override
  String get aboutLicenses => 'Licenses';

  @override
  String get aboutLicensesHelp => 'GNU GPL v3.0 and open-source components';

  @override
  String get aboutLegalese =>
      'Free software under the GNU GPL v3.0, provided without any warranty.';

  @override
  String get aboutDisclaimer => 'Disclaimer';

  @override
  String get aboutDisclaimerHelp => 'Full text on GitHub';

  @override
  String get aboutSource => 'Source code';

  @override
  String get aboutSourceHelp => 'Repository on GitHub';

  @override
  String get aboutOpensBrowser => 'Opens in the browser';

  @override
  String get disclaimerTitle => 'Disclaimer';

  @override
  String get disclaimerIntro =>
      'TunHub acts on your servers as root. Before you start, read the terms of use to the end.';

  @override
  String get disclaimerPurposeTitle => '1. Intended use';

  @override
  String get disclaimerPurpose =>
      'TunHub is open-source software for administering servers that the user owns or is lawfully entitled to manage, and for learning about network protocols, encryption and automation. It is an educational and research project that shows how network services are deployed, how secure channels work and how configurations are managed.\n\nTypical lawful uses: protecting traffic on public networks, remote access to your own infrastructure, joining your own devices into a private network, test and lab environments.';

  @override
  String get disclaimerNotTitle => '2. What the project is not';

  @override
  String get disclaimerNot =>
      '• TunHub is not a VPN service and provides no communication services. The author provides no servers, accounts, keys, subscriptions or access to any network or resource.\n• The project is not intended for accessing information resources that are restricted under applicable law and does not encourage doing so.\n• The project does not advertise or distribute means of accessing such resources. Protocol descriptions in the documentation are technical.\n• The project name is a label. It is not a call to any action and expresses no position on any authority.';

  @override
  String get disclaimerResponsibilityTitle => '3. Your responsibility';

  @override
  String get disclaimerResponsibility =>
      'By using TunHub you confirm that you:\n• assess on your own whether using the software and the protocols it configures is lawful in your country, in the country where your server is located and in the countries your traffic passes through;\n• comply with your hosting provider\'s terms and the rules of the services you connect to;\n• grant access to your servers only to people whose actions you are prepared to answer for;\n• bear full responsibility for any actions performed with the software and the configurations it produces.\n\nIf using the software is prohibited or restricted in your jurisdiction, do not use it.';

  @override
  String get disclaimerWarrantyTitle => '4. No warranty';

  @override
  String get disclaimerWarranty =>
      'The software is provided \"as is\", without warranty of any kind, express or implied, including fitness for a particular purpose, uninterrupted operation, security or freedom from errors. It acts on your servers as root: review the plan and keep backups before applying changes.\n\nIn no event shall the author or contributors be liable for any direct or indirect damage, data loss, blocked servers or accounts, provider sanctions or any legal consequences of using the software. This supplements sections 15 and 16 of the GNU GPL v3.0.';

  @override
  String get disclaimerThirdPartyTitle =>
      '5. Third-party components and services';

  @override
  String get disclaimerThirdParty =>
      'The software installs and uses third-party software (Mihomo, Xray, 3x-ui, AmneziaWG, TrustTunnel and others) and may work with Google Drive and GitHub. They are distributed and operated under their own licenses and terms; their authors are not affiliated with this project. Names and trademarks belong to their owners and are used only to indicate compatibility.';

  @override
  String get disclaimerPrivacyTitle => '6. Your data';

  @override
  String get disclaimerPrivacy =>
      'Server addresses and credentials, clients and settings are stored on this device. Data goes to Google Drive only after you sign in to Google, and only encrypted; client configurations you publish are stored in Drive unencrypted.\n\nThe app connects to your servers over SSH, to Google if you signed in, to GitHub to check versions and updates, and to public addresses during network checks. There is no analytics or telemetry.';

  @override
  String get disclaimerPrivacyLink => 'Privacy policy';

  @override
  String get disclaimerConsentTitle => '7. Acceptance';

  @override
  String get disclaimerConsent =>
      'By accepting these terms you confirm that you have read and accept them. If you do not accept them, do not use the software.';

  @override
  String get disclaimerReadHint => 'Scroll the text to the end';

  @override
  String get disclaimerAcknowledge => 'I have read and accept the terms';

  @override
  String get disclaimerAccept => 'Accept';

  @override
  String get disclaimerDecline => 'Exit';

  @override
  String get aboutVersionTitle => 'Version';

  @override
  String get aboutApp => 'App';

  @override
  String aboutAppVersion(String version, int build) {
    return '$version · build $build';
  }

  @override
  String get aboutVersionUnknown => 'Version unknown';

  @override
  String get aboutPlatform => 'Platform';

  @override
  String get aboutRunner => 'Server runner';

  @override
  String get aboutRunnerHelp =>
      'Bundled with the app, installed on servers on connect';

  @override
  String get aboutMihomo => 'Mihomo core';

  @override
  String get aboutCopy => 'Copy details';

  @override
  String get aboutCopied => 'Details copied';

  @override
  String get aboutChannel => 'Update channel';

  @override
  String get aboutOs => 'OS';

  @override
  String get aboutCommit => 'Commit';

  @override
  String get aboutInstallAppImage => 'AppImage';

  @override
  String get aboutInstallTarball => 'archive';

  @override
  String get aboutInstallWindowsInstaller => 'installer';

  @override
  String get aboutInstallWindowsPortable => 'portable';

  @override
  String licensesVersion(String version) {
    return 'Version $version';
  }

  @override
  String get licensesComponents => 'Components';

  @override
  String get licensesSearch => 'Search components';

  @override
  String get licensesSearchClear => 'Clear search';

  @override
  String get licensesNotFound => 'No components found';

  @override
  String licensesNotFoundHelp(String query) {
    return 'No component name contains “$query”.';
  }

  @override
  String licensesCount(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count licenses',
      one: '1 license',
    );
    return '$_temp0';
  }

  @override
  String get licensesLoadFailed => 'Could not read the licenses';

  @override
  String get realitySearchTitle => 'Find SNI';

  @override
  String get realitySearchFind => 'Find';

  @override
  String get realitySearchFindHelp =>
      'Looks for a suitable target and SNI among the server\'s neighbours. Probes run from this device.';

  @override
  String get realitySearchSource => 'Where to search';

  @override
  String get realitySearchNeighbors => 'Server neighbours';

  @override
  String get realitySearchOwn => 'Own addresses';

  @override
  String get realitySearchRange => 'Range';

  @override
  String get realitySearchOwnAddresses => 'IP addresses';

  @override
  String get realitySearchOwnHelp =>
      'Separated by spaces, commas or lines. Public addresses only, up to 256.';

  @override
  String get realitySearchPace => 'Search pace';

  @override
  String get realitySearchGentle => 'Gently';

  @override
  String get realitySearchFast => 'Fast';

  @override
  String get realitySearchGentleHelp =>
      'One connection at a time with a pause: slower, but fewer connections a minute.';

  @override
  String get realitySearchFastHelp =>
      'Several connections at once, with hardly a pause.';

  @override
  String realityConnectSnackBlocked(String sni) {
    return '$sni: the check was probably stopped by the provider\'s temporary limit';
  }

  @override
  String realityConnectBlockedHelp(String time) {
    return 'The check failed soon after the search or a series of checks from here, or failed the way a provider\'s temporary limit does, so the SNI is not rejected. Check again after $time or from another network.';
  }

  @override
  String get realityConnectBlocked =>
      'Probably the provider\'s temporary limit';

  @override
  String get realitySearchCooldownBody =>
      'The search checked the server\'s neighbours, and the provider may limit connections to them and to the server from this network for a while. SSH and the rest of the internet keep working, and the limit lifts by itself. A connection check may fail until then; that does not make the SNI bad.';

  @override
  String realitySearchCooldownTitle(String time) {
    return 'VPN to the server from this network may not work until $time';
  }

  @override
  String get realitySearchRememberHelp =>
      'You can change it under Where to search.';

  @override
  String get realitySearchRemember => 'Remember my choice';

  @override
  String get realitySearchPaceAsk => 'Ask on start';

  @override
  String get realitySearchFastCaution =>
      'More connections a minute: the server\'s neighbours and the provider are more likely to take it for a scan.';

  @override
  String get realitySearchServerFailed =>
      'The server could not go on with this search. Start a new one; if that does not help, reconnect to the server so the app service is updated.';

  @override
  String get realitySearchServerWaiting =>
      'No connection to the server. The search goes on there; the results appear once the connection is back.';

  @override
  String get realitySearchServerRunning =>
      'The search runs on the server. You can close the app: the results appear the next time you connect to the server.';

  @override
  String get realitySearchOnDeviceCaution =>
      'After the search the provider may limit VPN to the server from this network for about 15 minutes. SSH and the rest of the internet keep working.';

  @override
  String get realitySearchOnDeviceHelp =>
      'Addresses are checked from your network; keep the app open.';

  @override
  String get realitySearchOnDevice => 'From this device';

  @override
  String get realitySearchOnServerHelp =>
      'The server checks its neighbours itself; your network takes no part. You can close the app: the search goes on, and the results appear the next time you connect to the server.';

  @override
  String get realitySearchOnServer => 'On the server';

  @override
  String get realitySearchSite => 'Where to check addresses';

  @override
  String get realitySearchHowHelp =>
      'You can remember the choice and change it later under Where to search → Change.';

  @override
  String get realitySearchHow => 'How to search';

  @override
  String realitySearchAboutMinutes(int minutes) {
    return 'about $minutes min';
  }

  @override
  String get realitySearchNoAddresses => 'No suitable addresses';

  @override
  String get realitySearchChange => 'Change';

  @override
  String get realitySearchNoServerAddress =>
      'The server\'s public IPv4 is unknown. Connect to the server or enter own addresses.';

  @override
  String get realitySearchVpn =>
      'A VPN is on and could not be bypassed. TLS properties are reliable; timings describe the VPN.';

  @override
  String get realitySearchOtherNetwork =>
      'These results come from another network. Start again for this network.';

  @override
  String get realitySearchStoreFailed =>
      'Could not save the results on this device.';

  @override
  String get realitySearchStart => 'Start search';

  @override
  String get realitySearchRestart => 'Start again';

  @override
  String get realitySearchStop => 'Stop';

  @override
  String get realitySearchResume => 'Continue';

  @override
  String get realitySearchDiscovery => 'Looking for TLS on the addresses';

  @override
  String get realitySearchConfirmation => 'Checking certificate names';

  @override
  String get realitySearchStability => 'Re-checking the best';

  @override
  String get realitySearchDone => 'Search finished';

  @override
  String get realitySearchCancelled => 'Search stopped';

  @override
  String get realitySearchFailed => 'Search did not finish';

  @override
  String get realitySearchNetworkChanged => 'The device network changed';

  @override
  String get realitySearchRecommended => 'Recommended';

  @override
  String get realitySearchOthers => 'Others';

  @override
  String get realitySearchNothing => 'No suitable target found';

  @override
  String get realitySearchNothingHelp =>
      'Widen the range or enter own addresses.';

  @override
  String get realitySearchUse => 'Use';

  @override
  String get realitySearchWhy => 'Why';

  @override
  String get realitySearchDns => 'DNS';

  @override
  String get realitySearchNames => 'Certificate names';

  @override
  String get realitySearchPick => 'Select a candidate';

  @override
  String get realitySearchExport => 'Export';

  @override
  String get realitySearchCopyJson => 'Copy JSON';

  @override
  String get realitySearchCopyCsv => 'Copy CSV';

  @override
  String get realitySearchCopied => 'Copied';

  @override
  String get realitySearchCopyFailed => 'Could not copy';

  @override
  String get realityLevelTls => 'TLS';

  @override
  String get realityLevelPair => 'Pair verified';

  @override
  String get realityLevelCriteria => 'Fits REALITY';

  @override
  String get realityReasonSameNetwork => 'Same network as the server';

  @override
  String get realityReasonNearbyNetwork => 'Near the server\'s network';

  @override
  String get realityReasonFarNetwork => 'Far from the server';

  @override
  String get realityReasonDnsMatch => 'DNS points to this address';

  @override
  String get realityReasonDnsMismatch => 'DNS points to another address';

  @override
  String get realityReasonDnsUnresolved => 'DNS not confirmed';

  @override
  String get realityReasonModernKeyExchange => 'Modern key exchange';

  @override
  String get realityReasonStable => 'Answers are stable';

  @override
  String get realityReasonUnstable => 'Answers differ';

  @override
  String get realityReasonStabilityNotChecked => 'Stability not checked';

  @override
  String get realityReasonServerNotChecked => 'Not checked from the server';

  @override
  String get realityReasonRedirectNotChecked => 'Redirects not checked';

  @override
  String get realityReasonNotTls13 => 'No TLS 1.3';

  @override
  String get realityReasonNoH2 => 'No HTTP/2';

  @override
  String get realityReasonUnsupportedGroup => 'Unsuitable key exchange';

  @override
  String get realityReasonCertificateInvalid =>
      'Certificate not verified for this name';

  @override
  String get realityReasonHandshakeFailed => 'No TLS with this name';

  @override
  String get realityReasonKnownCdn => 'Address of a large CDN';

  @override
  String get realityReasonExpiresSoon => 'Certificate expires soon';

  @override
  String realitySearchPrefix(int prefix, int count) {
    return '/$prefix, up to $count addresses';
  }

  @override
  String realitySearchAddresses(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count addresses',
      one: '$count address',
    );
    return '$_temp0';
  }

  @override
  String realitySearchAbout(int seconds) {
    return 'about $seconds s';
  }

  @override
  String realitySearchFound(int tls, int suitable) {
    return 'TLS found: $tls, suitable: $suitable';
  }

  @override
  String realitySearchFoundToCheck(int tls, int candidates) {
    return 'TLS found: $tls, to check by name: $candidates';
  }

  @override
  String realitySearchFailedCode(String code) {
    return 'Code: $code';
  }

  @override
  String realitySearchScore(int score) {
    return 'Score $score of 100';
  }

  @override
  String get realityLevelServer => 'Checked from the server';

  @override
  String get realityReasonServerChecked => 'Checked from the server';

  @override
  String get realityReasonServerRejected =>
      'The server did not confirm this target';

  @override
  String get realitySearchServerCheck => 'Check from the server';

  @override
  String get realitySearchServerChecking => 'Checking the best from the server';

  @override
  String get realitySearchServerUnavailable =>
      'The server check is unavailable. Connect to the server and sign in to the panel, then check a candidate from its details.';

  @override
  String get realitySearchServerLatency => 'Server to target, ms';

  @override
  String realityLevelServerTime(int ms) {
    return 'From the server: $ms ms';
  }

  @override
  String get realitySearchVerifiedAddress => 'Verified address';

  @override
  String get realityLevelMihomo => 'Connection works';

  @override
  String get realityReasonMihomoWorking =>
      'The connection through the server works, 100 KB went through';

  @override
  String get realityReasonMihomoFailed =>
      'The connection through the server does not work';

  @override
  String get realityReasonMihomoInconclusive =>
      'The connection check gave no answer';

  @override
  String get realitySearchConnect => 'Check the connection';

  @override
  String get realitySearchConnectHelp =>
      'A temporary inbound with this target and SNI appears on the server for a few seconds; the device downloads 100 KB through it, then the inbound is removed.';

  @override
  String realitySearchConnectWait(int seconds) {
    return 'Next check in $seconds s: pauses between checks make a provider\'s temporary limit less likely.';
  }

  @override
  String get realitySearchConnecting => 'Checking the connection';

  @override
  String get realitySearchConnectingHelp =>
      'Temporary inbound on the server, 100 KB download';

  @override
  String get realitySearchConnection => 'Connection check';

  @override
  String get realityConnectStepCreate => 'Creating a temporary connection';

  @override
  String get realityConnectStepCreated => 'Temporary connection created';

  @override
  String get realityConnectStepDownload => 'Downloading 100 KB…';

  @override
  String get realityConnectStepDownloaded => '100 KB went through';

  @override
  String get realityConnectStepRemove => 'Removing the temporary connection';

  @override
  String get realityConnectCancel => 'Cancel';

  @override
  String get realityConnectCancelling => 'Cancelling…';

  @override
  String get realityConnectCancelled => 'Check cancelled';

  @override
  String get realityConnectCancelledHelp =>
      'The temporary connection was removed.';

  @override
  String get realityConnectWorks => 'The connection works';

  @override
  String get realityConnectWorksHelp =>
      '100 KB went through the server with this target and SNI.';

  @override
  String get realityConnectFails => 'The connection does not work';

  @override
  String get realityConnectFailsHelp =>
      'No data went through with this domain. Try another one.';

  @override
  String get realityConnectUnknown => 'Could not check';

  @override
  String get realityConnectUnknownHelp =>
      'The network or a VPN on this device seems to interfere. Turn the VPN off and try again.';

  @override
  String get realityConnectCleanup =>
      'Could not confirm the removal of the temporary connection';

  @override
  String get realityConnectCleanupHelp =>
      'The server removes it by itself within 15 minutes.';

  @override
  String get realityConnectAgain => 'Check again';

  @override
  String get realitySearchUseAnyway => 'Use anyway';

  @override
  String get realityLevelMihomoFailed => 'Does not work';

  @override
  String realityConnectWorksTime(String seconds) {
    return '100 KB went through; the check took $seconds s';
  }

  @override
  String realityConnectOtherPort(int port, int formPort) {
    return 'Checked on port $port: port $formPort is taken on the server. A provider or a hosting firewall may let these ports through differently.';
  }

  @override
  String realityConnectFormPort(int port) {
    return 'Checked on port $port, the port of this inbound.';
  }

  @override
  String realityConnectHighPort(int port) {
    return 'Checked on high port $port.';
  }

  @override
  String get realityConnectWhereTitle => 'Where to check the connection';

  @override
  String get realityConnectWhereMessage =>
      'A provider may treat the inbound\'s port and high ports differently.';

  @override
  String realityConnectOnInbound(int port) {
    return 'On the inbound\'s port ($port)';
  }

  @override
  String get realityConnectOnInboundHelp =>
      'As clients will connect. For the check the server opens a temporary inbound on this port.';

  @override
  String get realityConnectOnInboundLendHelp =>
      'This inbound holds the port: for the check it takes this target, SNI and transport itself, then gets its settings back. Its connections, this device\'s VPN through it included, drop for about half a minute.';

  @override
  String get realityConnectOnHigh => 'On a high port';

  @override
  String get realityConnectOnHighHelp =>
      'A temporary inbound on a free port 20000–61000. Current connections are not touched.';

  @override
  String realityConnectSnackWorks(String sni) {
    return '$sni: the connection works';
  }

  @override
  String realityConnectSnackFails(String sni) {
    return '$sni: the connection does not work';
  }

  @override
  String realityConnectSnackUnknown(String sni) {
    return '$sni: could not check the connection';
  }

  @override
  String get realityDetailsLatency => 'Latency';

  @override
  String get realityDetailsMore => 'More details';

  @override
  String realityDetailsLatencyDevice(int device) {
    return '$device ms from this device';
  }

  @override
  String realityDetailsLatencyBoth(int device, int server) {
    return '$device ms from this device · $server ms from the server';
  }

  @override
  String realityDetailsCertificate(String issuer, String date) {
    return '$issuer, until $date';
  }

  @override
  String get incidentTitle => 'Service history';

  @override
  String incidentLast(String time) {
    return 'Last failure · $time';
  }

  @override
  String get incidentSshUnavailable =>
      'No SSH connection. Service status is unknown.';

  @override
  String get incidentStatusUnavailable => 'Could not check the service status.';

  @override
  String get incidentRunning => 'Service is running';

  @override
  String get incidentStarting => 'Service is starting';

  @override
  String get incidentStopped => 'Service is stopped';

  @override
  String get incidentStartLimit => 'Service failed. Restart limit reached.';

  @override
  String get incidentFailed => 'Service failed';

  @override
  String get incidentMissing => 'Service is not installed';

  @override
  String get incidentNotRead => 'History has not been read yet';

  @override
  String get incidentEmpty => 'No failures recorded yet';

  @override
  String get incidentUnsupported =>
      'This service version does not record failures';

  @override
  String get incidentHistoryUnavailable => 'Failure history is unavailable';

  @override
  String get incidentRecent => 'Recent failures';

  @override
  String get incidentEmptyHint =>
      'Crashes, out-of-memory stops and timeouts will show up here.';

  @override
  String incidentObserved(String time) {
    return 'Last checked · $time';
  }

  @override
  String get incidentCrash => 'Unexpected exit';

  @override
  String get incidentOutOfMemory => 'Out of memory';

  @override
  String get incidentTimeout => 'Timed out';

  @override
  String incidentRepeated(String event, int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count times',
      one: '$count time',
    );
    return '$event · $_temp0';
  }

  @override
  String incidentTimes(int count) {
    String _temp0 = intl.Intl.pluralLogic(
      count,
      locale: localeName,
      other: '$count times',
      one: '$count time',
    );
    return '$_temp0';
  }

  @override
  String get incidentRefresh => 'Check';

  @override
  String get incidentPreview => 'Report preview';

  @override
  String get incidentPreviewInfo =>
      'The JSON file will contain the data shown below.';

  @override
  String get incidentSave => 'Save file';

  @override
  String get incidentSaved => 'Report saved';

  @override
  String get incidentSaveFailed => 'Could not save the report';

  @override
  String get githubIssueReportProblem => 'Report a problem';

  @override
  String get githubIssueCopyAndOpen => 'Copy summary and open GitHub';

  @override
  String get githubIssuePublicNotice =>
      'The issue will be public. Paste the summary into the GitHub form and review it before posting.';

  @override
  String get githubIssueSummaryCopied =>
      'Summary copied. Paste it into the GitHub form.';

  @override
  String get githubIssueCopyFailed => 'Could not copy the summary.';

  @override
  String get githubIssueBrowserFailed =>
      'Summary copied. Open TunHub Issues in your browser to paste it.';

  @override
  String get githubIssueAppTitle => '[Bug] TunHub app';

  @override
  String get githubIssueRunnerTitle => '[Bug] Runner service';

  @override
  String get githubIssueTemplate =>
      '## What happened?\n\n## What were you doing before the failure?\n\n## TunHub summary\n\nPaste the copied summary.';

  @override
  String get appFailureStartupNotice =>
      'TunHub recorded an error during a previous run. You can review the local report.';

  @override
  String get appFailureViewReport => 'Open report';

  @override
  String get appFailureDismiss => 'Dismiss';

  @override
  String get appFailureHistory => 'Recent errors';

  @override
  String get appFailureFlutter => 'Flutter error';

  @override
  String get appFailureDart => 'Unhandled Dart error';

  @override
  String get appFailureAboutHelp =>
      'Local error history and a report for GitHub';

  @override
  String get onboardingTitle => 'Getting started';

  @override
  String get onboardingSettingsSection => 'Help';

  @override
  String get onboardingSettingsHelp =>
      'Step by step, from a server to a client\'s QR code';

  @override
  String get onboardingInviteTitle => 'Take the guide?';

  @override
  String get onboardingShow => 'Start';

  @override
  String get onboardingNext => 'Next';

  @override
  String get onboardingDone => 'Done';

  @override
  String get onboardingInviteBody =>
      'Hints lead through the stages — account, server, protocol, client — to a QR code for the phone. You type and confirm everything yourself, and any stage can be skipped.';

  @override
  String get onboardingWithoutAccount => 'Without an account';

  @override
  String get onboardingContinue => 'Continue';

  @override
  String get onboardingClose => 'Close the guide';

  @override
  String get onboardingLater => 'Not now';

  @override
  String get onboardingSkipStage => 'Skip stage';

  @override
  String get onboardingInboundTargetTitle => 'A site to blend in with';

  @override
  String get onboardingInboundFindBody =>
      'The inbound cannot be saved without a REALITY target. Press “Find”: the app looks for a suitable site near the server and checks it. You can also type your own in the field.';

  @override
  String get onboardingInboundTargetBody =>
      'Another site\'s domain and port, for example www.example.com:443. Or press “Find”.';

  @override
  String get onboardingRealityStartTitle => 'Start the search';

  @override
  String get onboardingRealityStartBody =>
      'Press “Start search”: the app checks sites near the server and finds a suitable one.';

  @override
  String get onboardingRealityHowTitle => 'Choose how to search';

  @override
  String get onboardingRealityHowBody =>
      '“On the server” has the server check itself: your network takes no part, and you can close the app. “Gently” takes longer but looks less like a scan. You can remember the choice. Then press “Start search”.';

  @override
  String get onboardingRealitySearchingTitle => 'Looking for a site…';

  @override
  String get onboardingRealitySearchingBody =>
      'This takes a few minutes. The guide goes on once suitable sites are found.';

  @override
  String get onboardingRealityUseTitle => 'Choose a site';

  @override
  String get onboardingRealityUseBody =>
      'The first one in the list fits best: press “Use”. The app puts it into the form and checks it from the server.';

  @override
  String get onboardingPublicationSetupBody => 'Press “Profile publication”.';

  @override
  String get onboardingPublicationCloseTitle => 'Publication is on';

  @override
  String get onboardingPublicationCloseBody => 'Close the window.';

  @override
  String get onboardingPausedTitle => 'Guide paused';

  @override
  String get onboardingPausedBody =>
      'Continue when you are ready. A closed guide continues from here in Settings.';

  @override
  String onboardingStage(String phase, int current, int total) {
    return '$phase · stage $current of $total';
  }

  @override
  String get onboardingPhaseAccount => 'Account';

  @override
  String get onboardingPhaseServer => 'Server';

  @override
  String get onboardingPhaseConnection => 'Connection';

  @override
  String get onboardingPhaseProtocol => 'Protocol';

  @override
  String get onboardingPhasePublication => 'Publication';

  @override
  String get onboardingPhaseClient => 'Client';

  @override
  String onboardingNavigateTitle(String section) {
    return 'Open $section';
  }

  @override
  String get onboardingNavigateBody => 'Tap the section in the menu.';

  @override
  String get onboardingAccountTitle => 'Sign in to Google';

  @override
  String get onboardingAccountBody =>
      'If you used TunHub before, your data comes from the account by itself. Without an account, tap “Without an account”.';

  @override
  String get onboardingAccountSyncBody => 'Tap Synchronization.';

  @override
  String get onboardingAccountRowBody => 'Tap Google Drive to sign in.';

  @override
  String get onboardingAccountSignInBody =>
      'Tap “Sign in to Google”. On a computer sign-in continues in the browser.';

  @override
  String get onboardingAccountCloseTitle => 'Account connected';

  @override
  String get onboardingAccountCloseBody =>
      'Close the window. If the account holds TunHub data, it loads by itself.';

  @override
  String get onboardingAccountWaitTitle => 'Checking the account…';

  @override
  String get onboardingAccountWaitBody =>
      'If your servers are there, they will appear by themselves.';

  @override
  String get onboardingAddServerTitle => 'Connect your server';

  @override
  String get onboardingAddServerBody =>
      'Tap “Add server”: a form for the SSH connection opens.';

  @override
  String get onboardingServerNoteBody =>
      'Open the Servers section and the server list.';

  @override
  String get onboardingHostTitle => 'Server address';

  @override
  String get onboardingHostBody =>
      'The IP address or domain of the VPS from your hosting provider, for example 203.0.113.10.';

  @override
  String get onboardingPortTitle => 'SSH port';

  @override
  String get onboardingPortBody =>
      'Usually 22. Change it only if the provider gave another one.';

  @override
  String get onboardingUserTitle => 'SSH user';

  @override
  String get onboardingUserBody =>
      'Usually root or the name from the provider\'s email.';

  @override
  String get onboardingAuthTitle => 'How you sign in';

  @override
  String get onboardingAuthBody =>
      'With a password or a key file, as your provider says.';

  @override
  String get onboardingPasswordTitle => 'SSH password';

  @override
  String get onboardingPasswordBody => 'Kept encrypted on this device only.';

  @override
  String get onboardingKeyTitle => 'Key file';

  @override
  String get onboardingKeyBody =>
      'Choose the private key file. It is kept encrypted on this device only.';

  @override
  String get onboardingConnectTitle => 'Save and connect';

  @override
  String get onboardingConnectBody =>
      'The server name can stay empty. Tap “Save and connect”.';

  @override
  String get onboardingRetryHint =>
      'The connection failed: check this field and connect again.';

  @override
  String get onboardingOpenServerTitle => 'Open the server';

  @override
  String get onboardingOpenServerBody =>
      'Tap the server to continue setting it up.';

  @override
  String get onboardingConnectingTitle => 'Connecting to the server…';

  @override
  String get onboardingConnectingBody => 'This takes a few seconds.';

  @override
  String get onboardingTrustTitle => 'Check the server\'s identity';

  @override
  String get onboardingTrustBody =>
      'Compare the fingerprint with the VPS console. If it matches, trust it and continue.';

  @override
  String get onboardingServerErrorTitle => 'The connection failed';

  @override
  String get onboardingServerErrorBody =>
      'Tap the message: the app tries again or opens the connection settings.';

  @override
  String get onboardingReconnectTitle => 'Connect to the server';

  @override
  String get onboardingReconnectBody => 'On the server page, tap Connect.';

  @override
  String get onboardingPrivilegesTitle => 'A sudo password is needed';

  @override
  String get onboardingPrivilegesBody =>
      'The user is not root: tap here and enter the sudo password.';

  @override
  String get onboardingSudoBody => 'Enter the sudo password and tap Check.';

  @override
  String get onboardingPreparingTitle => 'Preparing the server…';

  @override
  String get onboardingPreparingBody =>
      'The app installs its helper on the server. You can keep using the app.';

  @override
  String get onboardingInstallVlessTitle => 'Install VLESS';

  @override
  String get onboardingInstallVlessBody =>
      'On the server page, tap the VLESS tile: the app offers to install what it needs.';

  @override
  String get onboardingInstallTitle => 'Confirm the installation';

  @override
  String get onboardingInstallBody =>
      'Tap Install. It runs on the server for a few minutes.';

  @override
  String get onboardingInstallingTitle => 'Installing components…';

  @override
  String get onboardingInstallingBody =>
      'No need to wait here: the guide continues when the installation ends.';

  @override
  String get onboardingOpenVlessTitle => 'Open VLESS';

  @override
  String get onboardingOpenVlessBody =>
      'On the server page, tap the VLESS tile.';

  @override
  String get onboardingPanelLoginTitle => 'Sign in to the panel';

  @override
  String get onboardingPanelLoginOpenBody =>
      'Tap the button and enter the 3x-ui panel\'s login and password.';

  @override
  String get onboardingPanelUserBody => 'Enter the 3x-ui panel\'s login.';

  @override
  String get onboardingPanelPasswordBody => 'Enter the panel\'s password.';

  @override
  String get onboardingPanelConnectBody => 'Tap Connect.';

  @override
  String get onboardingPanelSigningInTitle => 'Signing in to the panel…';

  @override
  String get onboardingInboundAddTitle => 'Add an inbound';

  @override
  String get onboardingInboundAddBody =>
      'Tap “Add inbound”: its default values are already chosen.';

  @override
  String get onboardingInboundSaveTitle => 'Save the inbound';

  @override
  String get onboardingInboundSaveBody =>
      'The other fields, XHTTP transport settings included, can stay as they are. After saving, the app applies the change on the server.';

  @override
  String get onboardingApplyingTitle => 'Applying the change on the server…';

  @override
  String get onboardingApplyingBody => 'The guide continues by itself.';

  @override
  String get onboardingPublicationTitle => 'Turn on profile publishing';

  @override
  String get onboardingPublicationNavBody =>
      'A client\'s QR code is the link to their profile on Google Drive. Open Settings.';

  @override
  String get onboardingPublicationOpenBody => 'Open Client profiles.';

  @override
  String get onboardingSettingsBackTitle => 'Back to the settings menu';

  @override
  String get onboardingServerBackTitle => 'Back to the server page';

  @override
  String get onboardingServerListBackTitle => 'Back to the list of servers';

  @override
  String get onboardingBackBody => 'Tap Back.';

  @override
  String get onboardingPublicationAuthorizeTitle =>
      'Allow access to Google Drive';

  @override
  String get onboardingPublicationAuthorizeBody =>
      'Client profiles are kept in a separate folder.';

  @override
  String get onboardingPublicationEnableBody =>
      'Tap Turn on. A new folder is fine.';

  @override
  String get onboardingAddClientTitle => 'Add a client';

  @override
  String get onboardingAddClientBody =>
      'A client is a person or a device. Each one gets their own profile.';

  @override
  String get onboardingClientNoteBody => 'Open the Clients section.';

  @override
  String get onboardingClientNameTitle => 'Client name';

  @override
  String get onboardingClientNameBody =>
      'Only you see it, for example “Masha\'s phone”.';

  @override
  String get onboardingClientSaveTitle => 'Save';

  @override
  String get onboardingClientSaveBody =>
      'The app gives the client access on the server.';

  @override
  String get onboardingOpenClientTitle => 'Open the client\'s card';

  @override
  String get onboardingOpenClientBody => 'Its profile\'s QR code is there.';

  @override
  String get onboardingPublishingTitle => 'The profile is on its way';

  @override
  String get onboardingPublishingBody =>
      'The QR code appears here once the profile is published.';

  @override
  String get onboardingQrTitle => 'Done: the profile\'s QR code';

  @override
  String get onboardingQrBody =>
      'Scan it in a Mihomo client on the phone. Tapping the QR copies the link.';

  @override
  String get onboardingSudoCheckTitle => 'Check the rights';

  @override
  String get onboardingSudoCheckBody => 'Tap Check.';

  @override
  String get sshGuardTitle => 'SSH brute-force protection';

  @override
  String get sshGuardActive => 'On';

  @override
  String get sshGuardInstalling => 'Installing…';

  @override
  String get sshGuardPending => 'Waits until the server is free';

  @override
  String sshGuardNextAttempt(String time) {
    return 'Next attempt · $time';
  }

  @override
  String get sshGuardFailed => 'Could not install';

  @override
  String get sshGuardDegraded => 'Installed, but not working';

  @override
  String get sshGuardRemoved => 'Removed by hand';

  @override
  String get sshGuardForeign => 'Set up outside the app';

  @override
  String get sshGuardUnsupported => 'Not available on this system';

  @override
  String get sshGuardRetry => 'Retry';

  @override
  String get sshGuardInstall => 'Install';

  @override
  String sshGuardRule(int retries, int find, int ban) {
    return '$retries failed sign-ins within $find min block the address for $ban min. Only SSH is blocked: VPN keeps working for it.';
  }

  @override
  String get sshGuardSelfBan =>
      'Mistype the password that often and your own address is blocked too: wait, or connect from another network.';

  @override
  String get sshGuardForeignHint =>
      'fail2ban was on the server before the app: the app leaves it and its settings as they are.';

  @override
  String get sshGuardRemovedHint =>
      'The app does not put a removed protection back on its own: tap Install.';

  @override
  String get sshGuardUnsupportedHint =>
      'The protection can only be installed on Ubuntu with systemd and APT.';

  @override
  String get sshGuardDisabled => 'Off';

  @override
  String get sshGuardTurningOff => 'Turning off…';

  @override
  String get sshGuardTurningOn => 'Turning on…';

  @override
  String get sshGuardSwitch => 'Protection on';

  @override
  String get sshGuardDisabledHint =>
      'Password guessing is not blocked. Turn the protection back on with its switch on the About server page.';

  @override
  String get sshGuardOffTitle => 'Turn off SSH protection?';

  @override
  String get sshGuardOffMessage =>
      'Password guessing on the server will no longer be blocked, and blocked addresses can connect again. fail2ban stays installed: you can turn the protection back on here.';

  @override
  String get sshGuardOffConfirm => 'Turn off';

  @override
  String get sshGuardPorts => 'SSH ports';

  @override
  String get sshGuardBansTitle => 'Blocked now';

  @override
  String get sshGuardBansNone => 'No address is blocked now.';

  @override
  String sshGuardBanLeft(int minutes) {
    return '$minutes min left';
  }

  @override
  String get sshGuardBanEnding => 'Lifting now';

  @override
  String get sshGuardUnban => 'Unblock';

  @override
  String sshGuardBansShowAll(int count) {
    return 'Show all ($count)';
  }

  @override
  String sshGuardBansMore(int count) {
    return '$count more are not listed.';
  }

  @override
  String sshGuardUnbanFailed(String address, String reason) {
    return 'Could not unblock $address: $reason';
  }

  @override
  String get sshGuardAttempts => 'Install attempts';

  @override
  String sshGuardAttemptsValue(int attempts, int max) {
    return '$attempts of $max';
  }

  @override
  String get sshGuardNextAttemptTitle => 'Next attempt';

  @override
  String get sshGuardFailedCode =>
      'Could not set up the brute-force protection.';

  @override
  String get sshGuardForeignCode =>
      'The server has its own fail2ban: the app does not change it.';

  @override
  String get sshGuardUnsupportedCode =>
      'The brute-force protection needs Ubuntu with systemd and APT.';

  @override
  String get sshGuardConfigFailedCode =>
      'fail2ban did not accept the protection settings.';

  @override
  String get sshGuardServiceFailedCode =>
      'The fail2ban service does not answer.';

  @override
  String sshPossiblyBanned(int minutes) {
    return 'This device\'s address may be blocked after failed sign-ins; the block lifts within $minutes min. Try again then or from another network.';
  }

  @override
  String get sshGuardStale => 'Not checked now: the last known state';
}
