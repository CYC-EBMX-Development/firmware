import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'desktop_ui.dart';
import 'firmware.dart';
import 'firmware_inventory_ui.dart';
import 'github.dart';
import 'update_ui.dart';
import 'updates.dart';
import 'workspace.dart';

void main() => runApp(const FirmwareTool());

class FirmwareTool extends StatefulWidget {
  const FirmwareTool({super.key});

  @override
  State<FirmwareTool> createState() => _FirmwareToolState();
}

class _FirmwareToolState extends State<FirmwareTool> {
  static const _themeKey = 'appearance.mode';
  ThemeMode _mode = ThemeMode.system;
  bool _updatingTheme = true;
  String? _themeProblem;

  @override
  void initState() {
    super.initState();
    _loadTheme();
  }

  Future<void> _loadTheme() async {
    var mode = ThemeMode.system;
    String? problem;
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = preferences.get(_themeKey);
      if (saved != null) {
        final storedMode = ThemeMode.values
            .where((mode) => mode.name == saved)
            .firstOrNull;
        if (storedMode == null) {
          problem = '保存的外观设置无效，已跟随系统。';
        } else {
          mode = storedMode;
        }
      }
    } on PlatformException {
      problem = '无法读取外观设置，已跟随系统。';
    } on MissingPluginException {
      problem = '无法读取外观设置，已跟随系统。';
    }
    if (!mounted) return;
    setState(() {
      _mode = mode;
      _themeProblem = problem;
      _updatingTheme = false;
    });
  }

  Future<void> _setTheme(ThemeMode mode) async {
    if (_updatingTheme || (mode == _mode && _themeProblem == null)) return;
    setState(() {
      _updatingTheme = true;
      _themeProblem = null;
    });
    const saveError = '无法保存外观设置，请重试。';
    String? problem;
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = await preferences.setString(_themeKey, mode.name);
      if (!saved) problem = saveError;
    } on PlatformException {
      problem = saveError;
    } on MissingPluginException {
      problem = saveError;
    }
    if (!mounted) return;
    setState(() {
      _updatingTheme = false;
      _themeProblem = problem;
      if (problem == null) _mode = mode;
    });
  }

  ThemeData _theme(Brightness brightness) {
    final colors =
        ColorScheme.fromSeed(
          seedColor: const Color(0xff146867),
          brightness: brightness,
        ).copyWith(
          tertiaryContainer: brightness == Brightness.light
              ? const Color(0xffffedc2)
              : const Color(0xff483600),
          onTertiaryContainer: brightness == Brightness.light
              ? const Color(0xff3f2d00)
              : const Color(0xffffedc2),
        );
    return ThemeData(colorScheme: colors);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: firmwareAppTitle,
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    themeMode: _mode,
    home: FirmwareHome(
      appearance: AppearanceSelector(
        mode: _mode,
        onChanged: _updatingTheme ? null : _setTheme,
        problem: _themeProblem,
      ),
    ),
  );
}

class FirmwareHome extends StatefulWidget {
  const FirmwareHome({super.key, required this.appearance});

  final Widget appearance;

  @override
  State<FirmwareHome> createState() => _FirmwareHomeState();
}

class _FirmwareHomeState extends State<FirmwareHome> {
  final _client = http.Client();
  late final _auth = GitHubAuth(_client, _tokens);
  final _tokens = const GitHubTokenStore(
    FlutterSecureStorage(
      mOptions: MacOsOptions(usesDataProtectionKeychain: false),
    ),
  );

  Directory? _root;
  GitHubIdentity? _identity;
  FirmwareBranch _branch = FirmwareBranch.test;
  WorkspaceSnapshot? _snapshot;
  bool _gitReady = false;
  bool _hasSavedToken = false;
  String? _updateToken;
  bool _busy = false;
  bool _installingUpdate = false;
  bool _synced = false;
  String? _syncProblem;
  GitHubUnavailable? _offlineProblem;
  FirmwarePage _page = FirmwarePage.devices;
  final _inventorySearch = TextEditingController();
  final _inventoryTitle = FocusNode(skipTraversal: true);
  FirmwareUsage? _inventoryFilter;
  String? _deletingFilename;
  final _notices = FirmwareNotices();
  late final _updates = GitHubUpdates(
    _client,
    Directory(p.join(Directory.systemTemp.path, updateDirectoryName)),
    platform: Platform.isMacOS
        ? UpdatePlatform.macosArm64
        : UpdatePlatform.windowsX64,
  );

  FirmwareWorkspace get _workspace =>
      FirmwareWorkspace(_root!, _branch, identity: _identity);

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _inventorySearch.dispose();
    _inventoryTitle.dispose();
    _notices.dispose();
    _client.close();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, {EntryKey? target}) async {
    if (_busy || _installingUpdate) return;
    setState(() => _busy = true);
    try {
      await action();
    } on AuthorizationRequired catch (error) {
      _resetSession();
      _updateToken = null;
      var message = error.message;
      try {
        await _tokens.clear();
        _hasSavedToken = false;
      } on PlatformException {
        _hasSavedToken = true;
        message += '\n无法清除系统安全存储中的旧 Token。';
      }
      _notify(NoticeKind.error, message);
    } on FirmwareProblem catch (error) {
      _notify(NoticeKind.error, error.message, target: target);
    } on FileSystemException catch (error) {
      _notify(NoticeKind.error, '工作区或文件读写失败：${error.message}', target: target);
    } on MissingPlatformDirectoryException {
      _notify(NoticeKind.error, '无法定位系统的应用数据目录。请检查账户和目录权限后重试。', target: target);
    } on PlatformException catch (error) {
      _notify(
        NoticeKind.error,
        '系统操作失败（${error.code}）。请检查文件访问、浏览器或系统安全存储后重试。',
        target: target,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _notify(NoticeKind kind, String text, {EntryKey? target}) {
    if (!mounted) return;
    final scope = [
      if (_identity != null) _branch.label,
      if (target != null) '${target.device} / ${target.variant}',
    ];
    _notices.show((
      kind: kind,
      text: text,
      scope: scope.isEmpty ? null : scope.join(' · '),
    ));
  }

  Future<void> _start() => _run(() async {
    final token = await _tokens.read();
    if (!mounted) return;
    _hasSavedToken = token != null;
    if (token == null) {
      _resetSession();
    } else {
      try {
        final identity = await _verifySavedToken(token);
        if (!mounted) return;
        _identity = identity;
        _offlineProblem = null;
      } on GitHubUnavailable catch (error) {
        if (!mounted) return;
        _identity = null;
        _offlineProblem = error;
      }
    }
    setState(() => _updateToken = _identity?.token);
    _gitReady = false;
    await FirmwareWorkspace.checkGit();
    _root = await getApplicationSupportDirectory();
    _gitReady = true;
    if (_identity != null || _offlineProblem != null) await _sync();
  });

  Future<GitHubIdentity> _verifySavedToken(String token) async {
    try {
      return await _auth.verify(token);
    } on GitHubUnavailable {
      rethrow;
    } on FirmwareProblem {
      if (mounted) {
        setState(() {
          _updateToken = null;
          _resetSession();
        });
      }
      rethrow;
    }
  }

  Future<void> _manageToken() async {
    if (_busy || _installingUpdate) return;
    final oldIdentity = _identity;
    var cleared = false;
    await showDialog<void>(
      context: context,
      builder: (context) => GitHubTokenDialog(
        hasSavedToken: _hasSavedToken,
        login: _identity?.login,
        onSave: (token) async {
          final identity = await _auth.verifyAndSave(token);
          if (mounted) setState(() => _useIdentity(identity));
        },
        onRetry: () async {
          final token = await _tokens.read();
          if (token == null) {
            throw const FirmwareProblem('本机没有已保存的 Token，请重新填写。');
          }
          final identity = await _verifySavedToken(token);
          if (mounted) setState(() => _useIdentity(identity));
        },
        onClear: () async {
          await _tokens.clear();
          cleared = true;
          if (mounted) {
            setState(() {
              _hasSavedToken = false;
              _updateToken = null;
              _resetSession();
            });
          }
        },
      ),
    );
    if (!mounted) return;
    if (cleared && _identity == null) {
      _notify(NoticeKind.success, '已清除本机 GitHub Token。');
    }
    if (_identity != null && !identical(oldIdentity, _identity)) {
      if (_gitReady) {
        await _run(_sync);
      } else {
        await _start();
      }
    }
  }

  void _useIdentity(GitHubIdentity identity) {
    _resetSession();
    _identity = identity;
    _hasSavedToken = true;
    _updateToken = identity.token;
  }

  void _resetSession() {
    _branch = FirmwareBranch.test;
    _identity = null;
    _snapshot = null;
    _synced = false;
    _syncProblem = null;
    _offlineProblem = null;
    _page = FirmwarePage.devices;
    _inventorySearch.clear();
    _inventoryFilter = null;
    if (mounted) _notices.dismiss();
  }

  Future<void> _sync() async {
    _synced = false;
    _syncProblem = null;
    final workspace = _workspace;
    if (_offlineProblem case final unavailable?) {
      _snapshot = null;
      _snapshot = await workspace.cachedAfter(unavailable);
      return;
    }
    try {
      final result = await workspace.syncWithFallback();
      _snapshot = result.snapshot;
      _syncProblem = result.problem;
      _synced = result.problem == null;
    } on AuthorizationRequired {
      rethrow;
    } on FirmwareProblem catch (error) {
      _snapshot = null;
      throw FirmwareProblem('无法同步分支，也无法使用本地快照。请检查问题后重试。\n${error.message}');
    }
  }

  Future<void> _switchBranch(FirmwareBranch branch) => _run(() async {
    setState(() {
      _branch = branch;
      _snapshot = null;
      _synced = false;
      _syncProblem = null;
      _notices.dismiss();
    });
    await _sync();
  });

  String? _inventoryDeletionBlock(WorkspaceSnapshot snapshot) {
    if (_offlineProblem != null) return '离线时只能浏览和下载本地快照。';
    if (snapshot.status != WorkspaceStatus.current ||
        snapshot.pendingPush != null) {
      return '请先在「设备固件」处理待推送或分叉的提交，再删除固件。';
    }
    if (!_synced) return '本地快照可下载，同步成功后才能删除固件。';
    return null;
  }

  Future<void> _downloadBinary(
    WorkspaceSnapshot snapshot,
    FirmwareBinary file,
  ) => _run(() async {
    final destination = await getSaveLocation(
      suggestedName: file.filename,
      confirmButtonText: '保存',
    );
    if (destination == null || !mounted) return;
    await _workspace.downloadBinary(snapshot, file, File(destination.path));
    _notify(NoticeKind.success, '已保存 ${p.basename(destination.path)}。');
  });

  Future<void> _downloadZip(
    WorkspaceSnapshot snapshot,
    List<FirmwareBinary> files,
  ) => _run(() async {
    final destination = await getSaveLocation(
      suggestedName: firmwareZipFilename(snapshot.branch, DateTime.now()),
      acceptedTypeGroups: [
        const XTypeGroup(label: 'ZIP', extensions: ['zip'], uniformTypeIdentifiers: ['public.zip-archive']),
      ],
      confirmButtonText: '保存',
    );
    if (destination == null || !mounted) return;
    await _workspace.downloadZip(snapshot, files, File(destination.path));
    _notify(NoticeKind.success, '已保存 ${p.basename(destination.path)}（${files.length} 个固件）。');
  });

  Future<void> _deleteBinaries(
    WorkspaceSnapshot snapshot,
    List<FirmwareBinary> files,
  ) =>
      _run(() async {
        if (_inventoryDeletionBlock(snapshot) case final problem?) {
          throw FirmwareProblem(problem);
        }
        for (final file in files) {
          if (file.deletionBlock case final problem?) {
            throw FirmwareProblem('${file.filename}：$problem');
          }
        }
        if (!await confirmFirmwareBatchDeletion(context, snapshot.branch, files) ||
            !mounted) {
          return;
        }
        final description = files.length == 1
            ? files.single.filename
            : '${files.length} 个固件';
        setState(() {
          _deletingFilename = description;
          _syncProblem = null;
        });
        try {
          _snapshot = await _workspace.deleteBinaries(snapshot, files);
          _synced = true;
          _notify(
            NoticeKind.success,
            '已从 ${snapshot.branch.label} 删除 $description。',
          );
          if (mounted) _inventoryTitle.requestFocus();
        } on AuthorizationRequired {
          rethrow;
        } on ReviewRequired {
          await _sync();
          rethrow;
        } on FirmwareProblem catch (error) {
          _synced = false;
          _syncProblem = error.message;
          _snapshot = await _workspace.cachedAfter(error);
          rethrow;
        } finally {
          _deletingFilename = null;
        }
      });

  Future<bool> _confirm(String title, String body, String button) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: Text(button),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _chooseBinary(
    EditKind kind, {
    String? device,
    EntryKey? target,
  }) => _run(() async {
    final snapshot = _snapshot!;
    final selected =
        target ??
        await showDialog<EntryKey>(
          context: context,
          builder: (context) =>
              _NewTargetDialog(device: device, snapshot: snapshot),
        );
    if (selected == null || !mounted) return;
    final expected = snapshot.changes[selected];
    final picked = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Firmware .bin', extensions: ['bin']),
      ],
    );
    if (picked == null || !mounted) return;
    if (!picked.name.toLowerCase().endsWith('.bin')) {
      throw const FirmwareProblem('请选择 .bin 固件文件。');
    }
    final length = await picked.length();
    if (length == 0 || length > maxBinaryBytes) {
      throw const FirmwareProblem('固件必须为非空 .bin 文件，且不能超过 100 MiB。');
    }
    if (!mounted) return;
    final selection = await showDialog<FirmwareVersionSelection>(
      context: context,
      builder: (_) => FirmwareVersionDialog(
        version: expected?.version ?? '',
        filename: picked.name,
        productionVersion: _branch == FirmwareBranch.main
            ? snapshot.manifest.entry(selected)?.version
            : null,
      ),
    );
    if (selection == null || !mounted) return;
    final filename = selection.filename;
    if (filename == null) throw const FirmwareProblem('缺少发布文件名，请重新选择固件。');
    _snapshot = await _workspace.saveFirmware(
      target: selected,
      kind: expected?.kind ?? kind,
      version: selection.version,
      filename: filename,
      binary: await picked.readAsBytes(),
      baseRevision: snapshot.revision,
      expected: expected,
    );
  }, target: target);

  Future<void> _editVersion(EntryKey target) => _run(() async {
    final snapshot = _snapshot!;
    final expected = snapshot.changes[target];
    final current = snapshot.manifest.entry(target)?.version;
    final selection = await showDialog<FirmwareVersionSelection>(
      context: context,
      builder: (_) => FirmwareVersionDialog(
        version: expected?.version ?? current!,
        productionVersion: _branch == FirmwareBranch.main ? current : null,
        allowUnchangedDate: expected?.binaryId == null,
      ),
    );
    if (selection == null || !mounted) return;
    _snapshot = await _workspace.saveDate(
      target: target,
      version: selection.version,
      baseRevision: snapshot.revision,
      expected: expected,
    );
  }, target: target);

  Future<void> _discard(FirmwareChange change) => _run(() async {
    if (await _confirm(
      '撤销此条目的更改？',
      '${change.target.device} / ${change.target.variant} 的未发布改动将被移除，其他条目不受影响。',
      '撤销更改',
    )) {
      _snapshot = await _workspace.discardChange(change);
      _notify(NoticeKind.success, '已撤销此条目的更改。', target: change.target);
    }
  }, target: change.target);

  Future<void> _publish(FirmwareChange change) => _run(() async {
    var possibleRemoteChange = false;
    var attemptedPush = false;
    try {
      final snapshot = _snapshot!;
      if (snapshot.status == WorkspaceStatus.diverged) {
        if (await _confirm(
          '在最新分支上恢复改动？',
          '本地提交会被保留。恢复后请重新检查此条目的上传预览；这一步不会推送。',
          '恢复改动',
        )) {
          possibleRemoteChange = true;
          _snapshot = await _workspace.recoverChange(change);
          _synced = true;
          _syncProblem = null;
        }
        return;
      }
      if (change.pendingCommit != null) {
        if (!await _confirm(
          _branch == FirmwareBranch.main ? '重试生产发布？' : '重试推送？',
          '将 ${change.target.device} / ${change.target.variant} 的现有提交推送到 ${_branch.label}，不会重新提交。',
          '重试推送',
        )) {
          return;
        }
        possibleRemoteChange = true;
        attemptedPush = true;
        _snapshot = await _workspace.retryPush(
          change,
          productionConfirmed: true,
        );
      } else {
        final preview = await _workspace.preview(change);
        if (!mounted) return;
        final message = await showDialog<String>(
          context: context,
          builder: (context) => _PreviewDialog(preview: preview),
        );
        if (message == null || !mounted) return;
        if (_branch == FirmwareBranch.main &&
            !await _confirm(
              '确认发布到 main（生产）？',
              '${change.target.device} / ${change.target.variant} 将发布版本 ${change.version} 到生产环境。',
              '发布到生产',
            )) {
          return;
        }
        possibleRemoteChange = true;
        attemptedPush = true;
        _snapshot = await _workspace.publish(
          preview,
          message,
          productionConfirmed: true,
          rollbackConfirmed: preview.rollback,
        );
      }
      _synced = true;
      _syncProblem = null;
      _notify(NoticeKind.success, '已上传此条目。', target: change.target);
    } on AuthorizationRequired {
      rethrow;
    } on ReviewRequired catch (original) {
      _snapshot = await _workspace.cachedAfter(original);
      rethrow;
    } on FirmwareProblem catch (original) {
      if (possibleRemoteChange) {
        _synced = false;
        _syncProblem = null;
        final cached = await _workspace.cachedAfter(original);
        _snapshot = cached;
        if (attemptedPush &&
            cached != null &&
            cached.pendingPush?.target == change.target) {
          final nextStep = switch (cached.status) {
            WorkspaceStatus.diverged => '请在对应条目恢复改动。',
            WorkspaceStatus.pendingPush => '请在对应条目重试推送。',
            WorkspaceStatus.current => '请先同步分支，再检查此条目的状态。',
          };
          _notify(
            NoticeKind.warning,
            '未确认推送成功。本地提交已保留，$nextStep\n${original.message}',
            target: change.target,
          );
          return;
        }
      }
      rethrow;
    }
  }, target: change.target);

  @override
  Widget build(BuildContext context) {
    if (!(Platform.isWindows || Platform.isMacOS)) {
      return _buildHome();
    }
    return FirmwareUpdates(
      token: _updateToken,
      busy: _busy,
      checksEnabled: kReleaseMode,
      service: _updates,
      install: _installUpdate,
      builder: (updates, progress, drawerChanged) => _buildHome(
        updates: updates,
        updateProgress: progress,
        drawerChanged: drawerChanged,
      ),
    );
  }

  Future<void> _installUpdate(DownloadedUpdate update) async {
    if (_busy || _installingUpdate) {
      throw const FirmwareProblem('请等待当前固件操作完成，再安装更新。');
    }
    setState(() => _installingUpdate = true);
    try {
      await const MethodChannel('cyc.firmware_tool/update').invokeMethod<void>(
        'install',
        {'path': update.file.path, 'sha256': update.release.sha256Hex},
      );
    } on PlatformException catch (error) {
      if (error.code == 'invalid_installer') {
        throw const InvalidUpdateInstaller();
      }
      if (error.code == 'untrusted_installer') {
        throw const InvalidUpdateInstaller(
          '无法确认安装包的 Developer ID 签名、公证或发布团队。请联系发布者。',
        );
      }
      rethrow;
    } finally {
      if (mounted) setState(() => _installingUpdate = false);
    }
  }

  Widget _buildHome({
    Widget? updates,
    Widget? updateProgress,
    ValueChanged<bool>? drawerChanged,
  }) {
    final snapshot = _snapshot;
    final workspaceReady =
        _gitReady && (_identity != null || _offlineProblem != null);
    return FirmwareDesktopScaffold(
      onManageToken: _busy || _installingUpdate ? null : _manageToken,
      page: workspaceReady ? _page : null,
      onPageChanged: workspaceReady && !_busy && !_installingUpdate
          ? (page) => setState(() => _page = page)
          : null,
      appearance: widget.appearance,
      updates: updates,
      onDrawerChanged: drawerChanged,
      body: FirmwareNoticeArea(
        notices: _notices,
        body: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (updateProgress != null) updateProgress,
            if (workspaceReady) _workspaceHeader(snapshot),
            if (_busy) const LinearProgressIndicator(),
            if (_deletingFilename case final filename?)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 6, 20, 0),
                child: Semantics(
                  liveRegion: true,
                  child: Text('正在删除 $filename…'),
                ),
              ),
            Expanded(
              child: !workspaceReady
                  ? _loginPanel()
                  : snapshot == null
                  ? Center(
                      child: Text(
                        _busy ? '正在同步 ${_branch.name}…' : '没有可显示的固件快照。',
                      ),
                    )
                  : _page == FirmwarePage.inventory
                  ? _inventory(snapshot)
                  : _devices(snapshot),
            ),
          ],
        ),
      ),
    );
  }

  Widget _inventory(WorkspaceSnapshot snapshot) {
    final deletionBlock = _inventoryDeletionBlock(snapshot);
    final available = !_busy && !_installingUpdate;
    return FirmwareInventory(
      key: ValueKey((snapshot.branch, snapshot.revision, snapshot.publishedRevision)),
      files: snapshot.binaries,
      search: _inventorySearch,
      filter: _inventoryFilter,
      onFilterChanged: (filter) => setState(() => _inventoryFilter = filter),
      deletionBlock: deletionBlock,
      onDownload: available ? (file) => _downloadBinary(snapshot, file) : null,
      onDelete: available && deletionBlock == null
          ? (file) => _deleteBinaries(snapshot, [file])
          : null,
      onDownloadZip: available ? (files) => _downloadZip(snapshot, files) : null,
      onDeleteBatch: available && deletionBlock == null
          ? (files) => _deleteBinaries(snapshot, files)
          : null,
    );
  }

  bool _canEdit(WorkspaceSnapshot snapshot) =>
      !_busy &&
      _identity != null &&
      snapshot.status == WorkspaceStatus.current &&
      snapshot.pendingPush == null;

  Widget _workspaceHeader(WorkspaceSnapshot? snapshot) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final offline = _offlineProblem;
    final problem = offline?.message ?? _syncProblem;
    return Material(
      color: colors.surfaceContainerLowest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Row(
              spacing: 8,
              children: [
                Expanded(
                  child: Focus(
                    focusNode: _page == FirmwarePage.inventory
                        ? _inventoryTitle
                        : null,
                    canRequestFocus: _page == FirmwarePage.inventory,
                    child: Text(
                      _page.title,
                      style: theme.textTheme.headlineSmall,
                    ),
                  ),
                ),
                if (snapshot != null && _page == FirmwarePage.devices)
                  OutlinedButton.icon(
                    onPressed: _canEdit(snapshot)
                        ? () => _chooseBinary(EditKind.addDevice)
                        : null,
                    icon: const Icon(Icons.add),
                    label: const Text('新增设备'),
                  ),
              ],
            ),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                FirmwareBranchSelector(
                  branch: _branch,
                  onChanged: _busy ? null : _switchBranch,
                ),
                OutlinedButton.icon(
                  onPressed: _busy
                      ? null
                      : offline != null
                      ? _start
                      : () => _run(_sync),
                  icon: const Icon(Icons.sync),
                  label: Text(offline != null ? '重新验证并同步' : '同步分支'),
                ),
              ],
            ),
            Wrap(
              spacing: 10,
              runSpacing: 6,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                if (_branch == FirmwareBranch.main)
                  _statusLabel(
                    '生产环境',
                    colors.tertiaryContainer,
                    colors.onTertiaryContainer,
                  ),
                if (snapshot != null || offline != null)
                  _statusLabel(
                    offline != null
                        ? '离线 · 只读'
                        : _synced
                        ? '已检查远端'
                        : '本地快照',
                    _synced
                        ? colors.primaryContainer
                        : colors.tertiaryContainer,
                    _synced
                        ? colors.onPrimaryContainer
                        : colors.onTertiaryContainer,
                  ),
                if (problem != null)
                  TextButton(
                    onPressed: () => _showSyncDetails(problem),
                    child: const Text('同步详情'),
                  ),
                if (snapshot != null)
                  Text(
                    '${snapshot.changes.length} 条待处理',
                    style: theme.textTheme.bodySmall,
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  void _showSyncDetails(String problem) {
    final offline = _offlineProblem != null;
    final details = offline
        ? '可浏览和下载已有的本地快照。恢复连接后，请重新验证并同步。'
        : '远端同步未完成，普通上传暂不可用。请检查问题后重新同步。';
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(offline ? '离线 · 只读' : '正在使用本地快照'),
        scrollable: true,
        content: SelectableText('$details\n\n$problem'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  Widget _statusLabel(String label, Color background, Color foreground) =>
      DecoratedBox(
        decoration: BoxDecoration(
          color: background,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Text(label, style: TextStyle(color: foreground)),
        ),
      );

  Widget _loginPanel() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Card.outlined(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              spacing: 8,
              children: [
                Icon(
                  Icons.memory,
                  color: Theme.of(context).colorScheme.primary,
                ),
                Text('固件工作区', style: Theme.of(context).textTheme.titleLarge),
                Text(
                  _identity == null
                      ? '使用个人 GitHub Token 授权后，即可管理 test 和 main 固件。'
                      : 'GitHub 已授权。请确认 Git 可用后重新检查。',
                  textAlign: TextAlign.center,
                ),
                if (_identity == null)
                  FilledButton(
                    onPressed: _busy ? null : _manageToken,
                    child: const Text('打开 Token 管理'),
                  ),
                TextButton(
                  onPressed: _busy ? null : _start,
                  child: const Text('重新检查 Git 和本地授权'),
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );

  Widget _devices(WorkspaceSnapshot snapshot) {
    final canEdit = _canEdit(snapshot);
    final colors = Theme.of(context).colorScheme;
    final devices = {
      ...snapshot.manifest.devices.keys,
      for (final target in snapshot.changes.keys) target.device,
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
      children: [
        if (devices.isEmpty) const ListTile(title: Text('此分支没有设备，可先新增设备。')),
        for (final device in devices)
          Card.outlined(
            margin: const EdgeInsets.only(bottom: 12),
            color: colors.surfaceContainerLowest,
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.dns_outlined),
                  title: Text(
                    device,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  trailing: snapshot.manifest.devices.containsKey(device)
                      ? TextButton.icon(
                          onPressed: canEdit
                              ? () => _chooseBinary(
                                  EditKind.addVariant,
                                  device: device,
                                )
                              : null,
                          icon: const Icon(Icons.add),
                          label: const Text('新增变体'),
                        )
                      : null,
                ),
                const Divider(height: 1, indent: 12, endIndent: 12),
                const SizedBox(height: 8),
                for (final variant in {
                  ...?snapshot.manifest.devices[device]?.keys,
                  for (final target in snapshot.changes.keys)
                    if (target.device == device) target.variant,
                })
                  _row(snapshot, (device: device, variant: variant), canEdit),
              ],
            ),
          ),
      ],
    );
  }

  Widget _row(WorkspaceSnapshot snapshot, EntryKey target, bool canEdit) {
    final change = snapshot.changes[target];
    final pending = change?.pendingCommit != null;
    return FirmwareEntryRow(
      key: ValueKey(target),
      variant: target.variant,
      current: snapshot.manifest.entry(target),
      change: change,
      status: pending
          ? snapshot.status == WorkspaceStatus.diverged
                ? WorkspaceStatus.diverged
                : WorkspaceStatus.pendingPush
          : WorkspaceStatus.current,
      outOfDate:
          change != null &&
          !pending &&
          change.baseRevision != snapshot.revision,
      onFirmware: canEdit
          ? () => _chooseBinary(EditKind.update, target: target)
          : null,
      onDate: canEdit ? () => _editVersion(target) : null,
      onDiscard: canEdit && change != null ? () => _discard(change) : null,
      onPublish:
          !_busy &&
              _identity != null &&
              change != null &&
              (pending || (canEdit && _synced && validVersion(change.version)))
          ? () => _publish(change)
          : null,
    );
  }
}

class FirmwareEntryRow extends StatelessWidget {
  const FirmwareEntryRow({
    super.key,
    required this.variant,
    required this.current,
    required this.change,
    required this.status,
    required this.outOfDate,
    required this.onFirmware,
    required this.onDate,
    required this.onDiscard,
    required this.onPublish,
  });

  final String variant;
  final FirmwareEntry? current;
  final FirmwareChange? change;
  final WorkspaceStatus status;
  final bool outOfDate;
  final VoidCallback? onFirmware;
  final VoidCallback? onDate;
  final VoidCallback? onDiscard;
  final VoidCallback? onPublish;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final changed = change;
    final entry = current;
    final statusLabel = switch (status) {
      WorkspaceStatus.current => '未发布',
      WorkspaceStatus.pendingPush => '待推送',
      WorkspaceStatus.diverged => '需恢复',
    };
    final action = switch (status) {
      WorkspaceStatus.current => '上传',
      WorkspaceStatus.pendingPush => '重试推送',
      WorkspaceStatus.diverged => '恢复改动',
    };
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(8),
        color: changed == null ? null : theme.colorScheme.secondaryContainer,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(variant, style: theme.textTheme.titleSmall),
              if (changed != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    ExcludeSemantics(
                      child: Icon(
                        Icons.circle,
                        size: 8,
                        color: theme.colorScheme.primary,
                      ),
                    ),
                    const SizedBox(width: 6),
                    Text(statusLabel),
                  ],
                ),
            ],
          ),
          if (entry != null)
            Text(
              '${changed == null ? '' : '当前：'}${entry.version} · ${entry.filename}',
            ),
          if (changed != null)
            Text(
              '待发布：${changed.version.isEmpty ? '请填写日期' : changed.version}'
              ' · ${changed.filename ?? entry?.filename ?? '固件不可用'}',
            ),
          if (outOfDate) const Text('分支已更新，上传前请检查当前值。'),
          const SizedBox(height: 4),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              if (status == WorkspaceStatus.current) ...[
                OutlinedButton(
                  onPressed: onFirmware,
                  child: const Text('修改固件'),
                ),
                OutlinedButton(onPressed: onDate, child: const Text('修改日期')),
              ],
              if (changed != null) ...[
                FilledButton(onPressed: onPublish, child: Text(action)),
                if (changed.pendingCommit == null)
                  TextButton(onPressed: onDiscard, child: const Text('撤销更改')),
              ],
            ],
          ),
        ],
      ),
    );
  }
}

class GitHubTokenDialog extends StatefulWidget {
  const GitHubTokenDialog({
    super.key,
    required this.hasSavedToken,
    required this.login,
    required this.onSave,
    required this.onRetry,
    required this.onClear,
  });

  final bool hasSavedToken;
  final String? login;
  final Future<void> Function(String) onSave;
  final Future<void> Function() onRetry;
  final Future<void> Function() onClear;

  @override
  State<GitHubTokenDialog> createState() => _TokenDialogState();
}

class _TokenDialogState extends State<GitHubTokenDialog> {
  static final _fineGrainedPage = Uri.https(
    'github.com',
    '/settings/personal-access-tokens/new',
  );
  static final _classicPage = Uri.https('github.com', '/settings/tokens/new');
  final _token = TextEditingController();
  final _inputKey = GlobalKey();
  late bool _hasSavedToken = widget.hasSavedToken;
  late String? _login = widget.login;
  bool _busy = false;
  Uri? _failedCreationPage;
  String? _inputProblem;
  String? _statusProblem;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy) return;
    if (_token.text.trim().isEmpty) {
      setState(() => _inputProblem = '请输入 GitHub Token。');
      _revealInput();
      return;
    }
    await _run(
      () => widget.onSave(_token.text),
      forInput: true,
      closeOnSuccess: true,
    );
    if (mounted && _inputProblem != null) _revealInput();
  }

  void _revealInput() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_inputKey.currentContext case final fieldContext?) {
        Scrollable.ensureVisible(fieldContext, alignment: 0.25);
      }
    });
  }

  Future<void> _retry() => _run(widget.onRetry, closeOnSuccess: true);

  Future<void> _run(
    Future<void> Function() action, {
    bool forInput = false,
    bool closeOnSuccess = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _inputProblem = null;
      _statusProblem = null;
    });
    String? problem;
    try {
      await action();
    } on FirmwareProblem catch (error) {
      problem = error.message;
    } on PlatformException {
      problem = '无法访问本机安全存储，请检查系统设置后重试。';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          if (forInput) {
            _inputProblem = problem;
          } else {
            _statusProblem = problem;
          }
        });
      }
    }
    if (mounted && closeOnSuccess && problem == null) Navigator.pop(context);
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除本机 Token？'),
        scrollable: true,
        content: const Text('这不会撤销 GitHub Token，也不会删除未发布的固件改动。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('确认清除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await widget.onClear();
      if (!mounted) return;
      _hasSavedToken = false;
      _login = null;
      _token.clear();
    });
  }

  Future<void> _openBrowser(Uri page) async {
    try {
      final opened = await launchUrl(
        page,
        mode: LaunchMode.externalApplication,
      );
      if (mounted) setState(() => _failedCreationPage = opened ? null : page);
    } on PlatformException {
      if (mounted) setState(() => _failedCreationPage = page);
    }
  }

  Widget _authorizationStatus(ThemeData theme) {
    final colors = theme.colorScheme;
    final (label, detail, icon, fill, ink) = switch (_login) {
      final login? => (
        '已授权：$login',
        '当前账号已通过 GitHub 验证。',
        Icons.check_circle_outline,
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      null when _hasSavedToken => (
        '已保存 · 待验证',
        '重新验证已有 Token，或在下方填写新 Token。',
        Icons.pending_outlined,
        colors.tertiaryContainer,
        colors.onTertiaryContainer,
      ),
      null => (
        '尚未配置 GitHub Token。',
        '验证并保存 Token 后即可开始管理固件。',
        Icons.lock_outline,
        colors.surfaceContainerHigh,
        colors.onSurface,
      ),
    };
    final actionStyle = TextButton.styleFrom(foregroundColor: ink);
    return Card(
      margin: EdgeInsets.zero,
      elevation: 0,
      color: fill,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Semantics(
            liveRegion: true,
            child: ListTile(
              leading: Icon(icon, color: ink),
              title: Text(label),
              subtitle: Text(detail),
              textColor: ink,
            ),
          ),
          if (_statusProblem case final problem?)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Semantics(
                liveRegion: true,
                child: Text(problem, style: TextStyle(color: colors.error)),
              ),
            ),
          if (_hasSavedToken)
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
              child: Wrap(
                children: [
                  if (_login == null)
                    TextButton.icon(
                      style: actionStyle,
                      onPressed: _busy ? null : _retry,
                      icon: const Icon(Icons.refresh),
                      label: const Text('重新验证'),
                    ),
                  TextButton.icon(
                    style: actionStyle,
                    onPressed: _busy ? null : _clear,
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('清除本机 Token'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _creationOption(String label, Uri page, String instructions) {
    final theme = Theme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 4,
      children: [
        TextButton.icon(
          style: TextButton.styleFrom(
            alignment: AlignmentDirectional.centerStart,
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
          ),
          onPressed: () => _openBrowser(page),
          icon: const Icon(Icons.open_in_new),
          label: Text(label),
        ),
        if (_failedCreationPage == page)
          Semantics(
            liveRegion: true,
            child: Text(
              '无法打开浏览器，请复制链接手动访问。',
              style: TextStyle(color: theme.colorScheme.error),
            ),
          ),
        SelectableText(
          page.toString(),
          style: theme.textTheme.bodySmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        Text(instructions),
      ],
    );
  }

  Widget _creationGuide(ColorScheme colors) => Card.outlined(
    margin: EdgeInsets.zero,
    color: colors.surfaceContainerLowest,
    clipBehavior: Clip.antiAlias,
    child: ExpansionTile(
      shape: const Border(),
      collapsedShape: const Border(),
      leading: const Icon(Icons.help_outline),
      title: const Text('Token 创建指南'),
      subtitle: const Text('Fine-grained（推荐）或 Classic'),
      dense: true,
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
      children: [
        const Divider(),
        const Text('使用有仓库写权限的 GitHub 账号创建 Token，并设置有效期。'),
        const SizedBox(height: 8),
        _creationOption(
          '创建 Fine-grained Token（推荐）',
          _fineGrainedPage,
          'Resource owner 选 $repositoryOwner，Repository access 只选 $repositoryName，'
              'Repository permissions 中将 Contents 设为 Read and write。若组织要求审批，请等管理员批准。',
        ),
        const Divider(height: 24),
        _creationOption(
          '创建 Classic Token（备选）',
          _classicPage,
          '组织允许 Classic 时才使用。私有仓库选 repo，仅操作公开仓库可选 public_repo。'
              'Classic 无法限定为单个仓库；若组织要求 SSO，请在 Token 列表点 Configure SSO 授权。',
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final hintStyle = theme.textTheme.bodySmall?.copyWith(
      color: colors.onSurfaceVariant,
    );
    return PopScope(
      canPop: !_busy,
      child: AlertDialog(
        constraints: const BoxConstraints(maxWidth: 560),
        insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        backgroundColor: colors.surfaceContainerLow,
        clipBehavior: Clip.antiAlias,
        titlePadding: EdgeInsets.zero,
        contentPadding: EdgeInsets.zero,
        actionsPadding: const EdgeInsets.fromLTRB(24, 8, 24, 14),
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 16),
              child: Row(
                spacing: 12,
                children: [
                  Container(
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: colors.primaryContainer,
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(Icons.key, color: colors.onPrimaryContainer),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      spacing: 4,
                      children: [
                        Text('Token 管理', style: theme.textTheme.titleLarge),
                        Text(
                          '$repositoryOwner/$repositoryName',
                          style: hintStyle,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            SizedBox(
              height: 3,
              child: _busy
                  ? const LinearProgressIndicator(semanticsLabel: '正在处理 Token')
                  : Divider(height: 3, color: colors.outlineVariant),
            ),
          ],
        ),
        content: SizedBox(
          width: 560,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Flexible(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(24, 16, 24, 20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 16,
                    children: [
                      _authorizationStatus(theme),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        spacing: 8,
                        children: [
                          TextField(
                            key: _inputKey,
                            controller: _token,
                            autofocus: true,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            enabled: !_busy,
                            decoration: InputDecoration(
                              labelText: _hasSavedToken
                                  ? '新的 GitHub Token'
                                  : 'GitHub Token',
                              border: const OutlineInputBorder(),
                              prefixIcon: const Icon(Icons.password),
                              errorText: _inputProblem,
                              errorMaxLines: 5,
                            ),
                            onChanged: (_) {
                              if (_inputProblem != null) {
                                setState(() => _inputProblem = null);
                              }
                            },
                            onSubmitted: (_) => _submit(),
                          ),
                          Text(
                            '验证通过后存入本机系统安全存储。生成后请立即复制，只粘贴到上方输入框，不要分享或提交到仓库。',
                            style: hintStyle,
                          ),
                        ],
                      ),
                      _creationGuide(colors),
                    ],
                  ),
                ),
              ),
              Divider(height: 1, color: colors.outlineVariant),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: _busy ? null : () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
          FilledButton.icon(
            onPressed: _busy ? null : _submit,
            icon: const Icon(Icons.check),
            label: const Text('验证并保存'),
          ),
        ],
      ),
    );
  }
}

class _NewTargetDialog extends StatefulWidget {
  const _NewTargetDialog({required this.device, required this.snapshot});
  final String? device;
  final WorkspaceSnapshot snapshot;

  @override
  State<_NewTargetDialog> createState() => _NewTargetDialogState();
}

class _NewTargetDialogState extends State<_NewTargetDialog> {
  final _form = GlobalKey<FormState>();
  final _device = TextEditingController();
  final _variant = TextEditingController();

  @override
  void dispose() {
    _device.dispose();
    _variant.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.device == null ? '新增设备' : '为 ${widget.device} 新增变体'),
    content: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (widget.device == null)
            TextFormField(
              controller: _device,
              autofocus: true,
              decoration: const InputDecoration(labelText: '设备名'),
              validator: (value) {
                final name = value?.trim() ?? '';
                if (name.isEmpty) return '请输入设备名';
                return (widget.snapshot.manifest.devices.containsKey(name) ||
                        widget.snapshot.changes.keys.any(
                          (target) => target.device == name,
                        ))
                    ? '已有同名设备'
                    : null;
              },
            ),
          TextFormField(
            controller: _variant,
            autofocus: widget.device != null,
            decoration: const InputDecoration(labelText: '变体名'),
            validator: (value) {
              final name = value?.trim() ?? '';
              if (name.isEmpty) return '请输入变体名';
              final device = widget.device;
              return device != null &&
                      (widget.snapshot.manifest.devices[device]?.containsKey(
                                name,
                              ) ==
                              true ||
                          widget.snapshot.changes.containsKey((
                            device: device,
                            variant: name,
                          )))
                  ? '已有同名变体'
                  : null;
            },
          ),
        ],
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(
        onPressed: () {
          if (_form.currentState!.validate()) {
            Navigator.pop(context, (
              device: widget.device ?? _device.text.trim(),
              variant: _variant.text.trim(),
            ));
          }
        },
        child: const Text('选择 .bin'),
      ),
    ],
  );
}

typedef FirmwareVersionSelection = ({String version, String? filename});

class FirmwareVersionDialog extends StatefulWidget {
  const FirmwareVersionDialog({
    super.key,
    required this.version,
    this.filename,
    this.productionVersion,
    this.allowUnchangedDate = false,
  });
  final String version;
  final String? filename;
  final String? productionVersion;
  final bool allowUnchangedDate;

  @override
  State<FirmwareVersionDialog> createState() => _VersionDialogState();
}

class _VersionDialogState extends State<FirmwareVersionDialog> {
  late final _filename = widget.filename == null
      ? null
      : TextEditingController(text: widget.filename);
  late final _controller = TextEditingController(
    text: widget.version.isNotEmpty
        ? widget.version
        : versionFromFilename(widget.filename ?? ''),
  );
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _filename?.dispose();
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, (
        version: _controller.text,
        filename: _filename?.text,
      ));
    }
  }

  @override
  Widget build(BuildContext context) {
    final filename = _filename;
    final detected = versionFromFilename(filename?.text ?? '');
    return AlertDialog(
      title: Text(filename == null ? '修改日期' : '确认固件和日期'),
      scrollable: true,
      content: Form(
        key: _form,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (filename != null) ...[
              TextFormField(
                controller: filename,
                decoration: const InputDecoration(
                  labelText: '发布文件名',
                  helperText: '仅用于上传，本地文件名不变。',
                  errorMaxLines: 5,
                ),
                textInputAction: TextInputAction.next,
                onChanged: (_) => setState(() {}),
                validator: (input) {
                  try {
                    validateBinaryName(input ?? '');
                    return null;
                  } on FirmwareProblem catch (error) {
                    return error.message;
                  }
                },
              ),
              if (detected == null)
                const Text('未从文件名识别到唯一日期，请检查或填写。')
              else if (_controller.text != detected)
                TextButton(
                  onPressed: () => setState(() => _controller.text = detected),
                  child: Text('使用识别日期 $detected'),
                )
              else
                Text('已从文件名识别日期：$detected'),
            ],
            TextFormField(
              controller: _controller,
              autofocus: true,
              decoration: const InputDecoration(labelText: '版本日期（YYYYMMDD）'),
              inputFormatters: [
                FilteringTextInputFormatter.digitsOnly,
                LengthLimitingTextInputFormatter(8),
              ],
              onChanged: filename == null ? null : (_) => setState(() {}),
              validator: (input) {
                final value = input ?? '';
                if (!validVersion(value)) return '请输入有效的版本日期';
                final previous = widget.productionVersion;
                if (previous != null &&
                    (value.compareTo(previous) < 0 ||
                        (value == previous && !widget.allowUnchangedDate))) {
                  return 'main 的版本日期必须晚于 $previous。';
                }
                return null;
              },
              onFieldSubmitted: (_) => _save(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(onPressed: _save, child: const Text('保存')),
      ],
    );
  }
}

class _PreviewDialog extends StatefulWidget {
  const _PreviewDialog({required this.preview});
  final ReleasePreview preview;

  @override
  State<_PreviewDialog> createState() => _PreviewDialogState();
}

class _PreviewDialogState extends State<_PreviewDialog> {
  late final _message = TextEditingController(
    text: widget.preview.suggestedMessage,
  );
  bool _rollbackConfirmed = false;

  @override
  void dispose() {
    _message.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final preview = widget.preview;
    final change = preview.change;
    final previous = preview.previous;
    return AlertDialog(
      title: Text('上传预览 · ${preview.branch.label}'),
      scrollable: true,
      content: SizedBox(
        width: 460,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              '${change.target.device} / ${change.target.variant}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              '当前：${previous == null ? '新条目' : '${previous.version} · ${previous.filename}'}',
            ),
            Text('发布：${change.version} · ${preview.filename}'),
            if (change.binaryId == null) const Text('仅修改日期，固件和更新说明不变。'),
            if (change.baseRevision != preview.revision)
              const Text('保存改动后分支已有变化。请以上方当前版本为准。'),
            if (preview.rollback)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                value: _rollbackConfirmed,
                onChanged: (value) =>
                    setState(() => _rollbackConfirmed = value ?? false),
                title: const Text('确认 test 同日更新或回退版本'),
              ),
            TextField(
              controller: _message,
              decoration: const InputDecoration(labelText: '提交说明'),
              onChanged: (_) => setState(() {}),
            ),
            const SizedBox(height: 8),
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              title: const Text('Git 文件详情'),
              children: [
                for (final path in preview.files.keys)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: SelectableText(path),
                  ),
              ],
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('取消'),
        ),
        FilledButton(
          onPressed:
              (preview.rollback && !_rollbackConfirmed) ||
                  _message.text.trim().isEmpty
              ? null
              : () => Navigator.pop(context, _message.text.trim()),
          child: Text(preview.branch == FirmwareBranch.main ? '继续确认' : '提交并推送'),
        ),
      ],
    );
  }
}
