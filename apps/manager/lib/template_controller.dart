import 'dart:async';

import 'package:antirkn_profile_compiler/antirkn_profile_compiler.dart';
import 'package:antirkn_domain/antirkn_domain.dart';
import 'package:flutter/foundation.dart';

/// The base config shipped with the app. The README links the same file.
const defaultTemplateAsset = 'assets/templates/default.yml';

typedef PreviewTemplate =
    Future<ProfileResult> Function(String, List<ProxyDescriptor>);

Future<ProfileResult> previewInBackground(
  String source,
  List<ProxyDescriptor> nodes,
) => compute(_preview, (source, nodes));

ProfileResult _preview((String, List<ProxyDescriptor>) input) =>
    const ProfileCompiler().preview(template: input.$1, proxies: input.$2);

class TemplateController extends ChangeNotifier {
  /// A blank stored [source] means no file was chosen: the built-in
  /// [defaultSource] is used and nothing is stored for it.
  TemplateController({
    required String source,
    required this.previewTemplate,
    this.defaultSource = '',
    this.pickTemplate,
    this.draftStore,
    this.coreValidator,
  }) : _custom = source.trim().isNotEmpty,
       source = source.trim().isNotEmpty ? source : defaultSource;

  /// The base config shipped with the app; empty when there is none.
  final String defaultSource;

  /// The source is the user's own file rather than [defaultSource].
  bool _custom;
  final TemplateDraftStore? draftStore;
  bool savingDraft = false;
  bool draftSaveFailed = false;
  int _draftRevision = 0;
  Future<void> _draftWrites = Future.value();
  final PreviewTemplate previewTemplate;
  final Future<ImportedTemplate?> Function()? pickTemplate;

  /// Checks an added base config with the client core before it is accepted.
  final CoreConfigValidator? coreValidator;

  /// The core's verdict on the accepted file, while it is the current source.
  CoreConfigCheck? coreCheck;

  /// Why the core rejected the last picked file; the source was kept.
  String? coreRejection;
  bool coreChecking = false;
  CancellationToken? _coreToken;
  String source;
  String? importedName;
  String? importError;
  bool importing = false;
  ProfileResult? result;
  bool busy = false;
  bool stale = true;
  bool failed = false;
  int _revision = 0;
  bool _disposed = false;

  /// The built-in base config is in use.
  bool get usesDefault => !_custom && defaultSource.isNotEmpty;

  /// The user's own file can be replaced by the built-in base config.
  bool get canReset => _custom && defaultSource.isNotEmpty;

  void edit(String value) {
    source = value;
    _custom = true;
    coreCheck = null;
    persistDraft();
    _changed();
  }

  Future<void> importFile() async {
    if (importing || busy || pickTemplate == null) return;
    importing = true;
    importError = null;
    coreRejection = null;
    notifyListeners();
    try {
      final imported = await pickTemplate!();
      if (_disposed || imported == null) return;
      final check = await _checkCore(imported.source);
      if (_disposed) return;
      // A file the core rejects never replaces the current base config: every
      // client profile is built from it.
      if (check?.status == CoreConfigStatus.invalid) {
        coreRejection = check!.code;
        return;
      }
      coreCheck = check;
      // The selected content becomes an independent in-memory editor draft.
      source = imported.source;
      _custom = true;
      importedName = imported.name;
      persistDraft();
      _changed();
      await refresh();
    } on FormatException catch (e) {
      if (!_disposed) {
        importError = e.message == 'template_size_limit'
            ? e.message
            : 'template_read_error';
      }
    } catch (_) {
      if (!_disposed) importError = 'template_read_error';
    } finally {
      if (!_disposed) {
        importing = false;
        notifyListeners();
      }
    }
  }

  /// Replaces the user's file with the built-in base config. The stored
  /// draft is cleared, so the base config of the installed app version is
  /// used from then on.
  Future<void> resetToDefault() async {
    if (!canReset || importing || busy) return;
    source = defaultSource;
    _custom = false;
    importedName = null;
    importError = null;
    coreRejection = null;
    coreCheck = null;
    persistDraft();
    _changed();
    await refresh();
  }

  Future<CoreConfigCheck?> _checkCore(String yaml) async {
    final validator = coreValidator;
    if (validator == null) return null;
    final token = _coreToken = CancellationToken();
    coreChecking = true;
    notifyListeners();
    try {
      return await validator.validate(yaml, token);
    } catch (e) {
      // A failed check is not a verdict on the file: it is added unchecked.
      debugPrint('template_core_check_failed type=${e.runtimeType}');
      return CoreConfigCheck(
        status: CoreConfigStatus.unavailable,
        code: 'validation_failed',
        profileHash: '',
        checkedAt: DateTime.now().toUtc(),
      );
    } finally {
      _coreToken = null;
      coreChecking = false;
    }
  }

  Future<void> persistDraft() {
    final store = draftStore;
    if (store == null) return Future.value();
    final text = _custom ? source : '';
    final revision = ++_draftRevision;
    savingDraft = true;
    draftSaveFailed = false;
    if (!_disposed) notifyListeners();
    _draftWrites = _draftWrites.then((_) async {
      if (revision != _draftRevision) return;
      try {
        await store.writeDraft(text);
      } catch (_) {
        if (revision == _draftRevision) draftSaveFailed = true;
      } finally {
        if (revision == _draftRevision) savingDraft = false;
        if (!_disposed) notifyListeners();
      }
    });
    return _draftWrites;
  }

  void _changed() {
    _revision++;
    stale = true;
    notifyListeners();
  }

  Future<void> refresh() async {
    if (busy) return;
    busy = true;
    failed = false;
    final revision = _revision;
    notifyListeners();
    try {
      final next = await previewTemplate(source, const []);
      if (!_disposed && revision == _revision) {
        result = next;
        stale = false;
      }
    } catch (_) {
      if (!_disposed) failed = true;
    } finally {
      if (!_disposed) {
        busy = false;
        notifyListeners();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _coreToken?.cancel();
    super.dispose();
  }
}
