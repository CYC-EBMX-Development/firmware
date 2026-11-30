import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'desktop_ui.dart';
import 'firmware.dart';
import 'github.dart';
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
    title: 'CYC 固件管理',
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
  bool _busy = false;
  bool _synced = false;
  bool _snapshotWarningDismissed = false;
  final _notices = <EntryKey?, FirmwareNotice>{};

  FirmwareWorkspace get _workspace =>
      FirmwareWorkspace(_root!, _branch, identity: _identity);

  @override
  void initState() {
    super.initState();
    _start();
  }

  @override
  void dispose() {
    _client.close();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, {EntryKey? target}) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notices.remove(target);
    });
    try {
      await action();
    } on AuthorizationRequired catch (error) {
      _resetSession();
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
    _notices[target] = (kind: kind, text: text);
  }

  Future<void> _start() => _run(() async {
    final token = await _tokens.read();
    _hasSavedToken = token != null;
    if (token == null) {
      _resetSession();
    } else {
      _identity = await _auth.verify(token);
    }
    _gitReady = false;
    await FirmwareWorkspace.checkGit();
    _root = await getApplicationSupportDirectory();
    _gitReady = true;
    if (_identity != null) await _sync();
  });

  Future<void> _manageToken() async {
    final oldIdentity = _identity;
    await showDialog<void>(
      context: context,
      builder: (context) => GitHubTokenDialog(
        hasSavedToken: _hasSavedToken,
        login: _identity?.login,
        onSave: (token) async {
          final identity = await _auth.verifyAndSave(token);
          if (mounted) setState(() => _useIdentity(identity));
          return identity.login;
        },
        onRetry: () async {
          final token = await _tokens.read();
          if (token == null) {
            throw const FirmwareProblem('本机没有已保存的 Token，请重新填写。');
          }
          final identity = await _auth.verify(token);
          if (mounted) setState(() => _useIdentity(identity));
          return identity.login;
        },
        onClear: () async {
          await _tokens.clear();
          if (mounted) {
            setState(() {
              _hasSavedToken = false;
              _resetSession();
              _notify(NoticeKind.success, '已清除本机 GitHub Token。');
            });
          }
        },
      ),
    );
    if (mounted && _identity != null && !identical(oldIdentity, _identity)) {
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
  }

  void _resetSession() {
    _branch = FirmwareBranch.test;
    _identity = null;
    _snapshot = null;
    _synced = false;
    _snapshotWarningDismissed = false;
    _notices.clear();
  }

  Future<void> _readCachedAfter(FirmwareProblem original) async {
    try {
      _snapshot = await _workspace.cached();
    } on FirmwareProblem catch (cached) {
      throw FirmwareProblem('${original.message}\n无法加载本地快照：${cached.message}');
    } on FileSystemException catch (cached) {
      throw FirmwareProblem('${original.message}\n无法加载本地快照：${cached.message}');
    }
  }

  Future<void> _sync() async {
    _synced = false;
    _snapshotWarningDismissed = true;
    try {
      final snapshot = await _workspace.sync();
      _snapshot = snapshot;
      _synced = true;
      switch (snapshot.status) {
        case WorkspaceStatus.current:
          _notify(NoticeKind.success, '已同步 ${_branch.name}');
        case WorkspaceStatus.pendingPush:
          _notify(NoticeKind.info, '已检查远端，仍有一个提交待推送。');
        case WorkspaceStatus.diverged:
          _notify(NoticeKind.warning, '本地待推送提交与远端分叉，请在对应条目恢复改动。');
      }
    } on AuthorizationRequired {
      rethrow;
    } on FirmwareProblem catch (original) {
      _snapshotWarningDismissed = false;
      await _readCachedAfter(original);
      rethrow;
    }
  }

  Future<void> _switchBranch(FirmwareBranch branch) => _run(() async {
    setState(() {
      _branch = branch;
      _snapshot = null;
      _synced = false;
      _notices.clear();
    });
    await _sync();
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
    validateBinaryName(picked.name);
    final length = await picked.length();
    if (length == 0 || length > maxBinaryBytes) {
      throw const FirmwareProblem('固件必须为非空 .bin 文件，且不能超过 100 MiB。');
    }
    if (!mounted) return;
    final version = await showDialog<String>(
      context: context,
      builder: (_) => FirmwareVersionDialog(
        version: expected?.version ?? '',
        filename: picked.name,
      ),
    );
    if (version == null || !mounted) return;
    _snapshot = await _workspace.saveFirmware(
      target: selected,
      kind: expected?.kind ?? kind,
      version: version,
      filename: picked.name,
      binary: await picked.readAsBytes(),
      baseRevision: snapshot.revision,
      expected: expected,
    );
  }, target: target);

  Future<void> _editVersion(EntryKey target) => _run(() async {
    final snapshot = _snapshot!;
    final expected = snapshot.changes[target];
    final version = await showDialog<String>(
      context: context,
      builder: (_) => FirmwareVersionDialog(
        version: expected?.version ?? snapshot.manifest.entry(target)!.version,
      ),
    );
    if (version == null || !mounted) return;
    _snapshot = await _workspace.saveDate(
      target: target,
      version: version,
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
      _notify(
        NoticeKind.success,
        '已撤销 ${change.target.device} / ${change.target.variant} 的更改。',
        target: change.target,
      );
    }
  }, target: change.target);

  Future<void> _publish(FirmwareChange change) => _run(() async {
    var possibleRemoteChange = false;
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
          _notify(
            NoticeKind.success,
            '已恢复改动，请重新检查上传预览。',
            target: change.target,
          );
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
        _snapshot = await _workspace.publish(
          preview,
          message,
          productionConfirmed: true,
          rollbackConfirmed: preview.rollback,
        );
      }
      _synced = true;
      _notify(
        NoticeKind.success,
        '已将 ${change.target.device} / ${change.target.variant} 上传到 ${_branch.name}。',
        target: change.target,
      );
    } on AuthorizationRequired {
      rethrow;
    } on ReviewRequired catch (original) {
      await _readCachedAfter(original);
      rethrow;
    } on FirmwareProblem catch (original) {
      if (possibleRemoteChange) {
        _synced = false;
        _snapshotWarningDismissed = false;
        await _readCachedAfter(original);
      }
      rethrow;
    }
  }, target: change.target);

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    final workspaceReady = _identity != null && _gitReady;
    final pageNotices = _notices.entries.where((entry) {
      final target = entry.key;
      return target == null ||
          snapshot == null ||
          (snapshot.manifest.entry(target) == null &&
              !snapshot.changes.containsKey(target));
    });
    final showSnapshotWarning =
        workspaceReady &&
        snapshot != null &&
        !_synced &&
        !_snapshotWarningDismissed;
    return FirmwareDesktopScaffold(
      onManageToken: _busy ? null : _manageToken,
      appearance: widget.appearance,
      body: LayoutBuilder(
        builder: (context, constraints) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (workspaceReady) _workspaceHeader(snapshot),
            if (_busy) const LinearProgressIndicator(),
            if (pageNotices.isNotEmpty || showSnapshotWarning)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: constraints.maxHeight / 3,
                ),
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 4),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    spacing: 8,
                    children: [
                      for (final entry in pageNotices)
                        NoticeBanner(
                          key: ValueKey(entry.key),
                          notice: entry.value,
                          onClose: () =>
                              setState(() => _notices.remove(entry.key)),
                        ),
                      if (showSnapshotWarning)
                        NoticeBanner(
                          notice: (
                            kind: NoticeKind.warning,
                            text: '正在显示本地快照，尚未同步远端。',
                          ),
                          onClose: () =>
                              setState(() => _snapshotWarningDismissed = true),
                        ),
                    ],
                  ),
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
                  : _devices(snapshot),
            ),
          ],
        ),
      ),
    );
  }

  bool _canEdit(WorkspaceSnapshot snapshot) =>
      !_busy &&
      snapshot.status == WorkspaceStatus.current &&
      snapshot.pendingPush == null;

  Widget _workspaceHeader(WorkspaceSnapshot? snapshot) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return Material(
      color: colors.surfaceContainerLowest,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 16, 20, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          spacing: 8,
          children: [
            Text('设备固件', style: theme.textTheme.headlineSmall),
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
                  onPressed: _busy ? null : () => _run(_sync),
                  icon: const Icon(Icons.sync),
                  label: const Text('同步分支'),
                ),
                if (snapshot != null)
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
                if (snapshot != null)
                  _statusLabel(
                    _synced ? '已检查远端' : '本地快照',
                    _synced
                        ? colors.primaryContainer
                        : colors.tertiaryContainer,
                    _synced
                        ? colors.onPrimaryContainer
                        : colors.onTertiaryContainer,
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
      notice: _notices[target],
      onCloseNotice: () => setState(() => _notices.remove(target)),
      onFirmware: canEdit
          ? () => _chooseBinary(EditKind.update, target: target)
          : null,
      onDate: canEdit ? () => _editVersion(target) : null,
      onDiscard: canEdit && change != null ? () => _discard(change) : null,
      onPublish:
          !_busy &&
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
    required this.notice,
    required this.onCloseNotice,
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
  final FirmwareNotice? notice;
  final VoidCallback onCloseNotice;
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
          if (notice case final notification?)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 8),
              child: NoticeBanner(notice: notification, onClose: onCloseNotice),
            ),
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
  final Future<String> Function(String) onSave;
  final Future<String> Function() onRetry;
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
  late bool _hasSavedToken = widget.hasSavedToken;
  late String? _login = widget.login;
  bool _busy = false;
  String? _browserProblem;
  String? _inputProblem;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_token.text.trim().isEmpty) {
      setState(() => _inputProblem = '请输入 GitHub Token。');
      return;
    }
    await _run(() async {
      final login = await widget.onSave(_token.text);
      if (!mounted) return;
      _login = login;
      _hasSavedToken = true;
      _token.clear();
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _inputProblem = null;
    });
    try {
      await action();
    } on FirmwareProblem catch (error) {
      _inputProblem = error.message;
    } on PlatformException {
      _inputProblem = '无法访问本机安全存储，请检查系统设置后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _clear() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('清除本机 Token？'),
        content: const Text('这不会撤销 GitHub Token，也不会删除未发布的固件改动。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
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
    const problem = '无法打开浏览器，请复制链接手动访问。';
    try {
      final opened = await launchUrl(
        page,
        mode: LaunchMode.externalApplication,
      );
      if (mounted) setState(() => _browserProblem = opened ? null : problem);
    } on PlatformException {
      if (mounted) setState(() => _browserProblem = problem);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: AlertDialog(
      title: const Text('Token 管理'),
      scrollable: true,
      content: SizedBox(
        width: 520,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              _login != null
                  ? '已授权：$_login'
                  : _hasSavedToken
                  ? '本机有已保存的 Token，尚未验证。'
                  : '尚未配置 GitHub Token。',
            ),
            if (_hasSavedToken)
              Wrap(
                children: [
                  if (_login == null)
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => _run(() async {
                              _login = await widget.onRetry();
                            }),
                      child: const Text('重新验证'),
                    ),
                  TextButton(
                    onPressed: _busy ? null : _clear,
                    child: const Text('清除本机 Token'),
                  ),
                ],
              ),
            if (_busy) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            TextField(
              controller: _token,
              autofocus: true,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              enabled: !_busy,
              decoration: InputDecoration(
                labelText: _hasSavedToken ? '新的 GitHub Token' : 'GitHub Token',
                errorText: _inputProblem,
                errorMaxLines: 5,
              ),
              onChanged: (_) {
                if (_inputProblem != null) setState(() => _inputProblem = null);
              },
              onSubmitted: (_) => _submit(),
            ),
            const SizedBox(height: 16),
            const Text('1. 用对固件仓库有写权限的账号登录 GitHub，创建 Token 并设置有效期。'),
            TextButton(
              onPressed: () => _openBrowser(_fineGrainedPage),
              child: const Text('创建 Fine-grained Token（推荐）'),
            ),
            SelectableText(_fineGrainedPage.toString()),
            const Text(
              'Resource owner 选 $repositoryOwner，Repository access 只选 $repositoryName，'
              'Repository permissions 中将 Contents 设为 Read and write。若组织要求审批，请等管理员批准。',
            ),
            TextButton(
              onPressed: () => _openBrowser(_classicPage),
              child: const Text('创建 Classic Token（备选）'),
            ),
            SelectableText(_classicPage.toString()),
            const Text(
              '组织允许 Classic 时才使用。私有仓库选 repo，仅操作公开仓库可选 public_repo。'
              'Classic 无法限定为单个仓库；若组织要求 SSO，请在 Token 列表点 Configure SSO 授权。',
            ),
            const SizedBox(height: 12),
            const Text('2. 生成后立即复制，只粘贴到上方输入框。不要分享 Token 或提交到仓库。'),
            const Text('验证通过后，Token 会保存到本机系统安全存储。'),
            if (_browserProblem case final problem?)
              Text(
                problem,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context),
          child: const Text('关闭'),
        ),
        FilledButton(
          onPressed: _busy ? null : _submit,
          child: const Text('验证并保存'),
        ),
      ],
    ),
  );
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

class FirmwareVersionDialog extends StatefulWidget {
  const FirmwareVersionDialog({
    super.key,
    required this.version,
    this.filename,
  });
  final String version;
  final String? filename;

  @override
  State<FirmwareVersionDialog> createState() => _VersionDialogState();
}

class _VersionDialogState extends State<FirmwareVersionDialog> {
  late final _detected = widget.filename == null
      ? null
      : versionFromFilename(widget.filename!);
  late final _controller = TextEditingController(
    text: widget.version.isEmpty ? _detected : widget.version,
  );
  final _form = GlobalKey<FormState>();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _save() {
    if (_form.currentState!.validate()) {
      Navigator.pop(context, _controller.text);
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.filename == null ? '修改日期' : '确认固件和日期'),
    scrollable: true,
    content: Form(
      key: _form,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (widget.filename case final filename?) ...[
            Text(filename),
            if (_detected == null)
              const Text('未从文件名识别到唯一日期，请检查或填写。')
            else if (widget.version.isNotEmpty && widget.version != _detected)
              TextButton(
                onPressed: () => _controller.text = _detected,
                child: Text('使用识别日期 $_detected'),
              )
            else
              Text('已从文件名识别日期：$_detected'),
          ],
          TextFormField(
            controller: _controller,
            autofocus: true,
            decoration: const InputDecoration(labelText: '版本日期（YYYYMMDD）'),
            inputFormatters: [
              FilteringTextInputFormatter.digitsOnly,
              LengthLimitingTextInputFormatter(8),
            ],
            validator: (value) =>
                validVersion(value ?? '') ? null : '请输入有效的版本日期',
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
