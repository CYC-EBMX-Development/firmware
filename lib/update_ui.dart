import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'firmware.dart';
import 'updates.dart';

class FirmwareUpdates extends StatefulWidget {
  const FirmwareUpdates({
    super.key,
    required this.token,
    required this.busy,
    required this.checksEnabled,
    required this.service,
    required this.install,
    required this.builder,
  });

  final String? token;
  final bool busy;
  final bool checksEnabled;
  final GitHubUpdates service;
  final Future<void> Function(DownloadedUpdate) install;
  final Widget Function(
    Widget sidebar,
    Widget? progress,
    ValueChanged<bool> drawerChanged,
  )
  builder;

  @override
  State<FirmwareUpdates> createState() => _FirmwareUpdatesState();
}

class _FirmwareUpdatesState extends State<FirmwareUpdates> {
  static const _preference = 'updates.checkOnStartup';
  bool _automatic = true;
  bool _saving = true;
  bool _drawerOpen = false;
  bool _scheduled = false;
  bool _checking = false;
  bool _presenting = false;
  bool _installing = false;
  bool _prompt = false;
  bool _automaticPrompt = false;
  String? _checkedToken;
  ({String label, String detail})? _status;
  String? _manualResult;
  AppVersion? _current;
  UpdateRelease? _offer;
  DownloadedUpdate? _ready;
  UpdateCancellation? _cancellation;
  int _received = 0;

  @override
  void initState() {
    super.initState();
    _loadPreference();
    if (widget.checksEnabled) _prune();
  }

  @override
  void didUpdateWidget(FirmwareUpdates oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.token != oldWidget.token) {
      _checkedToken = null;
      _status = null;
      _manualResult = null;
      _offer = null;
      _forgetReady();
      _prompt = false;
      _cancellation?.cancel();
    }
  }

  @override
  void dispose() {
    _cancellation?.cancel();
    _forgetReady();
    super.dispose();
  }

  Future<void> _prune() async {
    try {
      await widget.service.pruneOldDownloads(DateTime.now());
    } on FileSystemException {
      debugPrint('Could not remove expired update downloads.');
    }
  }

  Future<void> _discard(DownloadedUpdate update) async {
    try {
      await widget.service.discard(update);
    } on FileSystemException {
      debugPrint('Could not remove a staged update.');
    }
  }

  void _forgetReady() {
    final ready = _ready;
    _ready = null;
    if (ready != null && !_installing) _discard(ready);
  }

  Future<void> _loadPreference() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final saved = preferences.get(_preference);
      if (!mounted) return;
      setState(() {
        _automatic = saved is bool ? saved : true;
        if (saved != null && saved is! bool) {
          _status = (label: '设置异常', detail: '自动更新设置无效，已恢复默认开启。');
        }
      });
    } on PlatformException {
      _status = (label: '设置异常', detail: '无法读取自动更新设置，已使用默认设置。');
    } on MissingPluginException {
      _status = (label: '设置异常', detail: '无法读取自动更新设置，已使用默认设置。');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _setAutomatic(bool enabled) async {
    setState(() => _saving = true);
    var saved = false;
    try {
      final preferences = await SharedPreferences.getInstance();
      saved = await preferences.setBool(_preference, enabled);
    } on PlatformException {
      saved = false;
    } on MissingPluginException {
      saved = false;
    }
    if (!mounted) return;
    setState(() {
      _saving = false;
      if (saved) {
        _automatic = enabled;
        if (!enabled && _automaticPrompt) _prompt = false;
      } else {
        _status = (label: '保存失败', detail: '无法保存自动更新设置，请重试。');
      }
    });
  }

  void _schedule() {
    if (_scheduled) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted) return;
      final token = widget.token;
      if (widget.checksEnabled &&
          !_saving &&
          _automatic &&
          !_checking &&
          token != null &&
          token != _checkedToken) {
        _check(manual: false);
      } else if (_prompt &&
          !_presenting &&
          !_drawerOpen &&
          !widget.busy &&
          ModalRoute.of(context)?.isCurrent != false) {
        _present();
      }
    });
  }

  Future<void> _check({required bool manual}) async {
    if (!widget.checksEnabled) {
      if (manual) {
        _report(
          '当前是开发版本，不会检查更新。请使用正式版（Release）检查更新。',
          label: '开发版',
          manual: true,
        );
      }
      return;
    }
    final token = widget.token;
    if (token == null) {
      if (manual) {
        _report('请先在「Token 管理」保存有效 Token。', label: '未授权', manual: true);
      }
      return;
    }
    setState(() {
      _checkedToken = token;
      _checking = true;
      _status = null;
      _manualResult = null;
      _offer = null;
      _prompt = false;
      _automaticPrompt = false;
    });
    try {
      final info = await PackageInfo.fromPlatform();
      final current = AppVersion.parse(info.version, installed: true);
      if (current == null) throw const FirmwareProblem('无法识别当前应用版本。');
      final result = await widget.service.check(token, current);
      if (!mounted || widget.token != token || (!manual && !_automatic)) return;
      if (result.update case final offer?) {
        setState(() {
          final ready = _ready;
          if (ready != null &&
              (ready.release.version.compareTo(offer.version) != 0 ||
                  ready.release.sha256Hex != offer.sha256Hex)) {
            _forgetReady();
          }
          _current = current;
          _offer = offer;
          _status = _ready == null
              ? (label: '有新版', detail: '可更新至 ${offer.version}。')
              : (label: '已下载', detail: '新版已下载并校验。');
          _automaticPrompt = !manual;
          _prompt = true;
        });
      } else {
        _forgetReady();
        _report(
          result.published ? '当前已是最新版本。' : '尚未发布正式的工具版本。',
          label: result.published ? '最新版' : '未发布',
          manual: manual,
        );
      }
    } on FirmwareProblem catch (error) {
      if (mounted && widget.token == token) {
        _report(error.message, manual: manual);
      }
    } on PlatformException {
      if (mounted && widget.token == token) {
        _report('无法读取当前应用版本。', manual: manual);
      }
    } on MissingPluginException {
      if (mounted && widget.token == token) {
        _report('无法读取当前应用版本。', manual: manual);
      }
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  void _report(String message, {String label = '失败', bool manual = false}) {
    setState(() {
      _status = (label: label, detail: message);
      if (manual) {
        _manualResult = message;
        _automaticPrompt = false;
        _prompt = true;
      }
    });
  }

  Future<void> _present() async {
    _presenting = true;
    _prompt = false;
    _automaticPrompt = false;
    final result = _manualResult;
    _manualResult = null;
    try {
      if (result != null) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('检查更新'),
            content: Text(result),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('关闭'),
              ),
            ],
          ),
        );
      } else if (_ready case final ready?) {
        final confirmed = await _confirmInstall(ready);
        if (mounted && confirmed && identical(_ready, ready)) {
          await _install(ready);
        }
      } else if (_offer case final offer?) {
        final token = widget.token;
        final confirmed = await _confirmDownload(offer);
        if (mounted && confirmed && token != null && widget.token == token) {
          _download(offer, token);
        }
      }
    } finally {
      if (mounted) setState(() => _presenting = false);
    }
  }

  Future<bool> _confirmDownload(UpdateRelease offer) async {
    final size = (offer.size / (1024 * 1024)).toStringAsFixed(1);
    return await showDialog<bool>(
          context: context,
          builder: (context) => AlertDialog(
            title: Text('发现新版本 ${offer.version}'),
            scrollable: true,
            content: SizedBox(
              width: 460,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text('当前版本：$_current    安装包：$size MiB'),
                  const SizedBox(height: 16),
                  Text('更新内容', style: Theme.of(context).textTheme.titleSmall),
                  const SizedBox(height: 8),
                  SelectableText(
                    offer.notes.isEmpty ? '发布者未提供更新说明。' : offer.notes,
                  ),
                  TextButton(
                    onPressed: () => _openRelease(context, offer.page),
                    child: const Text('在 GitHub 上查看发布说明'),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('稍后'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: const Text('下载更新'),
              ),
            ],
          ),
        ) ??
        false;
  }

  Future<void> _openRelease(BuildContext context, Uri page) async {
    try {
      if (await launchUrl(page, mode: LaunchMode.externalApplication)) return;
    } on PlatformException {
      // Use the same user-visible error as a rejected launch.
    } on MissingPluginException {
      // Use the same user-visible error as a rejected launch.
    }
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('无法打开浏览器，请在 GitHub 仓库的 Releases 查看说明。')),
      );
    }
  }

  Future<void> _download(UpdateRelease offer, String token) async {
    final cancellation = UpdateCancellation();
    setState(() {
      _cancellation = cancellation;
      _received = 0;
      _status = null;
    });
    try {
      final downloaded = await widget.service.download(
        token,
        offer,
        cancellation: cancellation,
        onProgress: (received) {
          if (mounted) setState(() => _received = received);
        },
      );
      if (!mounted || widget.token != token) {
        await _discard(downloaded);
        return;
      }
      setState(() {
        _ready = downloaded;
        _status = (label: '已下载', detail: '新版已下载并校验。');
        _prompt = true;
      });
    } on UpdateCancelled {
      if (mounted && widget.token == token) {
        _report('已取消下载。', label: '已取消');
      }
    } on FirmwareProblem catch (error) {
      if (mounted && widget.token == token) {
        _report(error.message, manual: true);
      }
    } on FileSystemException {
      if (mounted && widget.token == token) {
        _report('无法保存更新，请检查磁盘空间及目录权限后重试。', manual: true);
      }
    } finally {
      if (mounted) setState(() => _cancellation = null);
    }
  }

  Future<bool> _confirmInstall(DownloadedUpdate ready) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('版本 ${ready.release.version} 已下载'),
          content: Text(switch (widget.service.platform) {
            UpdatePlatform.macosArm64 =>
              '安装包已通过 SHA-256 校验。签名和公证通过后，应用将打开磁盘映像并退出。'
                  '\n\n请把新版拖入「应用程序」，选择「替换」，再从 Finder 打开。',
            UpdatePlatform.windowsX64 =>
              '安装包已通过 SHA-256 校验。继续后，应用将关闭并打开安装向导。'
                  '\n\n内部试用安装包可能未签名，Windows SmartScreen 可能提示未知发布者。'
                  '如对来源有疑问，请取消并联系发布者。',
          }),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('稍后'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('退出并安装'),
            ),
          ],
        ),
      ) ??
      false;

  Future<void> _install(DownloadedUpdate ready) async {
    setState(() => _installing = true);
    try {
      await widget.install(ready);
    } on InvalidUpdateInstaller catch (error) {
      if (mounted) {
        _ready = null;
        await _discard(ready);
        if (mounted) _report(error.message, manual: true);
      }
    } on FirmwareProblem catch (error) {
      if (mounted) _report(error.message, manual: true);
    } on PlatformException {
      if (mounted) {
        _report('无法启动安装交接；应用仍在运行。请重试，或从 GitHub 下载并手动安装。', manual: true);
      }
    } on MissingPluginException {
      if (mounted) {
        _report('当前应用没有安装交接组件；请从 GitHub 下载并手动安装。', manual: true);
      }
    } finally {
      if (mounted) setState(() => _installing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ModalRoute.isCurrentOf(context);
    _schedule();
    final downloading = _cancellation != null;
    final offer = _offer;
    final occupied = _checking || downloading || _installing;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
    );
    const padding = EdgeInsets.symmetric(horizontal: 12);
    final status = _checking ? (label: '检查中', detail: '正在检查更新…') : _status;
    return widget.builder(
      Builder(
        builder: (context) => Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ListTile(
              shape: shape,
              contentPadding: padding,
              minTileHeight: 44,
              minLeadingWidth: 20,
              horizontalTitleGap: 8,
              leading: const Icon(Icons.system_update_alt, size: 20),
              title: Row(
                children: [
                  const Expanded(
                    child: Text(
                      '检查更新',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (status != null) ...[
                    const SizedBox(width: 8),
                    Flexible(
                      child: Tooltip(
                        message: status.detail,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 3,
                            ),
                            child: Text(
                              status.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: theme.textTheme.labelSmall?.copyWith(
                                color: colors.onSurfaceVariant,
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              onTap: occupied
                  ? null
                  : () {
                      if (_drawerOpen) Scaffold.of(context).closeDrawer();
                      _check(manual: true);
                    },
            ),
            if (_ready != null)
              ListTile(
                leading: const Icon(Icons.download_done),
                title: const Text('安装已下载的更新'),
                onTap: occupied
                    ? null
                    : () {
                        if (_drawerOpen) Scaffold.of(context).closeDrawer();
                        setState(() {
                          _automaticPrompt = false;
                          _prompt = true;
                        });
                      },
              ),
            Tooltip(
              message: widget.checksEnabled
                  ? '应用启动时自动检查更新'
                  : '开发版本不会自动检查更新',
              child: SwitchListTile(
                shape: shape,
                contentPadding: padding,
                title: Text(
                  '自动检查更新',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.bodyMedium,
                ),
                value: _automatic,
                onChanged: _saving || !widget.checksEnabled ? null : _setAutomatic,
              ),
            ),
          ],
        ),
      ),
      downloading && offer != null
          ? ListTile(
              title: Text(
                _received == offer.size
                    ? '正在校验安装包…'
                    : '正在下载版本 ${offer.version}… ${_received * 100 ~/ offer.size}%',
              ),
              subtitle: LinearProgressIndicator(value: _received / offer.size),
              trailing: TextButton(
                onPressed: _cancellation?.cancel,
                child: const Text('取消下载'),
              ),
            )
          : null,
      (opened) => setState(() => _drawerOpen = opened),
    );
  }
}
