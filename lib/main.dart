import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'firmware.dart';
import 'github.dart';
import 'workspace.dart';

void main() => runApp(const FirmwareTool());

class FirmwareTool extends StatelessWidget {
  const FirmwareTool({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'CYC 固件管理',
    theme: ThemeData(colorSchemeSeed: const Color(0xff146867)),
    home: const FirmwareHome(),
  );
}

class FirmwareHome extends StatefulWidget {
  const FirmwareHome({super.key});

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
  String? _problem;
  String? _message;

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

  Future<void> _run(Future<void> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _problem = null;
      _message = null;
    });
    try {
      await action();
    } on AuthorizationRequired catch (error) {
      _resetSession();
      try {
        await _tokens.clear();
        _hasSavedToken = false;
      } on PlatformException {
        _hasSavedToken = true;
        _problem = '${error.message}\n无法清除系统安全存储中的旧 Token。';
      }
      _problem ??= error.message;
    } on FirmwareProblem catch (error) {
      _problem = error.message;
    } on FileSystemException catch (error) {
      _problem = '工作区或文件读写失败：${error.message}';
    } on MissingPlatformDirectoryException {
      _problem = '无法定位系统的应用数据目录。请检查账户和目录权限后重试。';
    } on PlatformException catch (error) {
      _problem = '系统操作失败（${error.code}）。请检查文件访问、浏览器或系统安全存储后重试。';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _start() => _run(() async {
    _gitReady = false;
    await FirmwareWorkspace.checkGit();
    _gitReady = true;
    _root = await getApplicationSupportDirectory();
    final token = await _tokens.read();
    _hasSavedToken = token != null;
    if (token == null) return;
    _identity = await _auth.verify(token);
    await _sync();
  });

  Future<void> _configureToken() async {
    final token = await showDialog<String>(
      context: context,
      builder: (context) => GitHubTokenDialog(replacing: _hasSavedToken),
    );
    if (token == null || !mounted) return;
    await _run(() async {
      final GitHubIdentity identity;
      try {
        identity = await _auth.verifyAndSave(token);
      } on AuthorizationRequired catch (error) {
        throw FirmwareProblem(error.message);
      }
      _resetSession();
      _identity = identity;
      _hasSavedToken = true;
      if (mounted) setState(() {});
      await _sync();
    });
  }

  Future<void> _clearToken() => _run(() async {
    await _tokens.clear();
    _hasSavedToken = false;
    _resetSession();
    _message = '已清除本机 GitHub Token。';
  });

  void _resetSession() {
    _branch = FirmwareBranch.test;
    _identity = null;
    _snapshot = null;
    _synced = false;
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
    try {
      final snapshot = await _workspace.sync();
      _snapshot = snapshot;
      _synced = true;
      _message = switch (snapshot.status) {
        WorkspaceStatus.current => '已同步 ${_branch.name}',
        WorkspaceStatus.pendingPush => '已检查远端，仍有一个提交待推送。',
        WorkspaceStatus.diverged => '本地待推送提交与远端分叉，请恢复草稿。',
      };
    } on AuthorizationRequired {
      rethrow;
    } on FirmwareProblem catch (original) {
      await _readCachedAfter(original);
      rethrow;
    }
  }

  Future<void> _switchBranch(FirmwareBranch branch) => _run(() async {
    setState(() {
      _branch = branch;
      _snapshot = null;
      _synced = false;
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
    String? variant,
  }) => _run(() async {
    final snapshot = _snapshot!;
    if (snapshot.draft != null &&
        !await _confirm('替换当前草稿？', '已有未上传的固件，本次选择会替换该草稿。', '替换')) {
      return;
    }
    if (!mounted) return;
    final EntryKey? target;
    if (kind == EditKind.update) {
      target = (device: device!, variant: variant!);
    } else {
      target = await showDialog<EntryKey>(
        context: context,
        builder: (context) =>
            _NewTargetDialog(device: device, manifest: snapshot.manifest),
      );
    }
    if (target == null || !mounted) return;
    final picked = await openFile(
      acceptedTypeGroups: const [
        XTypeGroup(label: 'Firmware .bin', extensions: ['bin']),
      ],
    );
    if (picked == null) return;
    validateBinaryName(picked.name);
    final length = await picked.length();
    if (length == 0 || length > maxBinaryBytes) {
      throw const FirmwareProblem('固件必须为非空 .bin 文件，且不能超过 100 MiB。');
    }
    final draft = ReleaseDraft(
      kind: kind,
      target: target,
      filename: picked.name,
      binary: await picked.readAsBytes(),
      version: versionFromFilename(picked.name) ?? '',
      baseRevision: snapshot.revision,
    );
    _snapshot = await _workspace.saveDraft(draft);
    if (draft.version.isEmpty) {
      if (mounted) await _editVersion();
    }
    _message = '固件已导入并保存为草稿。';
  });

  Future<void> _editVersion() async {
    final draft = _snapshot!.draft!;
    final version = await showDialog<String>(
      context: context,
      builder: (context) => _VersionDialog(version: draft.version),
    );
    if (version != null) {
      _snapshot = await _workspace.saveDraft(draft.revise(version: version));
    }
  }

  Future<void> _publish() => _run(() async {
    var possibleRemoteChange = false;
    try {
      final snapshot = _snapshot!;
      final draft = snapshot.draft!;
      if (snapshot.status == WorkspaceStatus.diverged) {
        if (await _confirm(
          '从远端恢复草稿？',
          '本地待推送提交与远端分叉。恢复会先保留该提交，再用最新远端重新准备草稿，不会推送。',
          '恢复草稿',
        )) {
          possibleRemoteChange = true;
          _snapshot = await _workspace.recoverDraft();
          _synced = true;
          _message = '已恢复草稿，请检查新的发布预览。';
        }
        return;
      }
      if (snapshot.status == WorkspaceStatus.pendingPush) {
        if (!await _confirm(
          _branch == FirmwareBranch.main ? '重试生产发布？' : '重试推送？',
          '将 ${draft.target.device} / ${draft.target.variant} 的现有提交推送到 ${_branch.label}，不会重新提交。',
          '重试推送',
        )) {
          return;
        }
        possibleRemoteChange = true;
        _snapshot = await _workspace.retryPush(productionConfirmed: true);
      } else {
        final preview = await _workspace.preview();
        if (!mounted) return;
        final message = await showDialog<String>(
          context: context,
          builder: (context) => _PreviewDialog(preview: preview),
        );
        if (message == null || !mounted) return;
        if (_branch == FirmwareBranch.main &&
            !await _confirm(
              '确认发布到 main（生产）？',
              '${draft.target.device} / ${draft.target.variant} 将发布版本 ${draft.version} 到生产环境。',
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
      _message = '已上传到 ${_branch.name}。';
    } on AuthorizationRequired {
      rethrow;
    } on ReviewRequired catch (original) {
      await _readCachedAfter(original);
      rethrow;
    } on FirmwareProblem catch (original) {
      if (possibleRemoteChange) {
        _synced = false;
        await _readCachedAfter(original);
      }
      rethrow;
    }
  });

  @override
  Widget build(BuildContext context) {
    final snapshot = _snapshot;
    return Scaffold(
      appBar: AppBar(
        title: const Text('CYC 固件管理'),
        actions: [
          if (_identity case final identity?) ...[
            Center(child: Text(identity.login)),
            TextButton(
              onPressed: _busy ? null : _configureToken,
              child: const Text('更换 Token'),
            ),
          ],
          if (_hasSavedToken)
            TextButton(
              onPressed: _busy ? null : _clearToken,
              child: const Text('清除本机 Token'),
            ),
          const SizedBox(width: 16),
        ],
      ),
      body: Column(
        children: [
          if (_identity != null)
            Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                spacing: 12,
                runSpacing: 12,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SegmentedButton<FirmwareBranch>(
                    segments: [
                      for (final branch in FirmwareBranch.values)
                        ButtonSegment(value: branch, label: Text(branch.label)),
                    ],
                    selected: {_branch},
                    onSelectionChanged: _busy
                        ? null
                        : (value) => _switchBranch(value.single),
                  ),
                  OutlinedButton.icon(
                    onPressed: _busy ? null : () => _run(_sync),
                    icon: const Icon(Icons.sync),
                    label: const Text('更新'),
                  ),
                  FilledButton.icon(
                    onPressed:
                        _busy ||
                            !(_synced ||
                                snapshot?.status ==
                                    WorkspaceStatus.pendingPush ||
                                snapshot?.status == WorkspaceStatus.diverged) ||
                            snapshot?.draft == null
                        ? null
                        : _publish,
                    icon: const Icon(Icons.cloud_upload_outlined),
                    label: Text(switch (snapshot?.status) {
                      WorkspaceStatus.pendingPush => '重试推送',
                      WorkspaceStatus.diverged => '恢复草稿',
                      _ => '上传',
                    }),
                  ),
                ],
              ),
            ),
          if (_busy) const LinearProgressIndicator(),
          if (_problem case final problem?) _Notice(text: problem, error: true),
          if (_message case final message?)
            _Notice(text: message, error: false),
          if (_identity != null && snapshot != null && !_synced)
            const _Notice(text: '当前显示本地快照，尚未同步远端。', error: false),
          Expanded(
            child: _identity == null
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
    );
  }

  Widget _loginPanel() => Center(
    child: SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Text('使用个人 GitHub Token 授权后，即可管理 test 和 main 固件。'),
          const SizedBox(height: 16),
          if (_gitReady && _root != null)
            FilledButton(
              onPressed: _busy ? null : _configureToken,
              child: Text(_hasSavedToken ? '更换 Token' : '输入 GitHub Token'),
            ),
          TextButton(
            onPressed: _busy ? null : _start,
            child: const Text('重新检查 Git 和本地授权'),
          ),
        ],
      ),
    ),
  );

  Widget _devices(WorkspaceSnapshot snapshot) {
    final canEdit = !_busy && snapshot.status == WorkspaceStatus.current;
    final draft = snapshot.draft;
    return ListView(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
      children: [
        if (draft != null)
          Card(
            child: ListTile(
              leading: const Icon(Icons.edit_document),
              title: Text(
                '${draft.target.device} / ${draft.target.variant} · ${draft.filename}',
              ),
              subtitle: Text(
                '${switch (snapshot.status) {
                  WorkspaceStatus.current => draft.baseRevision != snapshot.revision ? '分支已更新，请检查草稿' : '待上传草稿',
                  WorkspaceStatus.pendingPush => '已提交，待推送',
                  WorkspaceStatus.diverged => '与远端分叉，请恢复草稿',
                }} · ${draft.version.isEmpty ? '尚未选择版本日期' : draft.version}',
              ),
              trailing: TextButton(
                onPressed: canEdit ? () => _run(_editVersion) : null,
                child: const Text('修改版本日期'),
              ),
            ),
          ),
        ListTile(
          title: Text('设备固件', style: Theme.of(context).textTheme.titleLarge),
          trailing: OutlinedButton.icon(
            onPressed: canEdit ? () => _chooseBinary(EditKind.addDevice) : null,
            icon: const Icon(Icons.add),
            label: const Text('新增设备'),
          ),
        ),
        if (snapshot.manifest.devices.isEmpty)
          const ListTile(title: Text('此分支没有设备。')),
        for (final device in snapshot.manifest.devices.entries)
          Card(
            child: Column(
              children: [
                ListTile(
                  title: Text(
                    device.key,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                  trailing: TextButton.icon(
                    onPressed: canEdit
                        ? () => _chooseBinary(
                            EditKind.addVariant,
                            device: device.key,
                          )
                        : null,
                    icon: const Icon(Icons.add),
                    label: const Text('新增变体'),
                  ),
                ),
                for (final variant in device.value.entries)
                  ListTile(
                    title: Text('${variant.key} · ${variant.value.version}'),
                    subtitle: Text(variant.value.filename),
                    trailing: OutlinedButton(
                      onPressed: canEdit
                          ? () => _chooseBinary(
                              EditKind.update,
                              device: device.key,
                              variant: variant.key,
                            )
                          : null,
                      child: const Text('更新固件'),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }
}

class GitHubTokenDialog extends StatefulWidget {
  const GitHubTokenDialog({super.key, required this.replacing});

  final bool replacing;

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
  String? _browserProblem;
  String? _inputProblem;

  @override
  void dispose() {
    _token.dispose();
    super.dispose();
  }

  void _submit() {
    if (_token.text.trim().isEmpty) {
      setState(() => _inputProblem = '请输入 GitHub Token。');
      return;
    }
    Navigator.pop(context, _token.text);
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
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.replacing ? '更换 GitHub Token' : '输入 GitHub Token'),
    scrollable: true,
    content: SizedBox(
      width: 520,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          TextField(
            controller: _token,
            autofocus: true,
            obscureText: true,
            autocorrect: false,
            enableSuggestions: false,
            decoration: InputDecoration(
              labelText: 'GitHub Token',
              errorText: _inputProblem,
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
        onPressed: () => Navigator.pop(context),
        child: const Text('取消'),
      ),
      FilledButton(onPressed: _submit, child: const Text('验证并保存')),
    ],
  );
}

class _Notice extends StatelessWidget {
  const _Notice({required this.text, required this.error});
  final String text;
  final bool error;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    return Container(
      constraints: const BoxConstraints(maxHeight: 140),
      color: error ? colors.errorContainer : colors.secondaryContainer,
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: SingleChildScrollView(
        child: SelectableText(
          text,
          style: TextStyle(
            color: error
                ? colors.onErrorContainer
                : colors.onSecondaryContainer,
          ),
        ),
      ),
    );
  }
}

class _NewTargetDialog extends StatefulWidget {
  const _NewTargetDialog({required this.device, required this.manifest});
  final String? device;
  final FirmwareManifest manifest;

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
                return widget.manifest.devices.containsKey(name)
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
              return widget.manifest.devices[widget.device]?.containsKey(
                        name,
                      ) ==
                      true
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

class _VersionDialog extends StatefulWidget {
  const _VersionDialog({required this.version});
  final String version;

  @override
  State<_VersionDialog> createState() => _VersionDialogState();
}

class _VersionDialogState extends State<_VersionDialog> {
  late final _controller = TextEditingController(text: widget.version);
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
    title: const Text('版本日期'),
    content: Form(
      key: _form,
      child: TextFormField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'YYYYMMDD'),
        inputFormatters: [
          FilteringTextInputFormatter.digitsOnly,
          LengthLimitingTextInputFormatter(8),
        ],
        validator: (value) => validVersion(value ?? '') ? null : '请输入有效的版本日期',
        onFieldSubmitted: (_) => _save(),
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
    final draft = preview.draft;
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
              '${draft.target.device} / ${draft.target.variant}',
              style: Theme.of(context).textTheme.titleMedium,
            ),
            Text(
              '当前：${previous == null ? '新条目' : '${previous.version} · ${previous.filename}'}',
            ),
            Text('发布：${draft.version} · ${draft.filename}'),
            if (draft.baseRevision != preview.revision)
              const Text('草稿创建后分支已有变化。请以上方当前版本为准。'),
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
