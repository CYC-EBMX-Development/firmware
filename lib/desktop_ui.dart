import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'firmware.dart';

const firmwareAppTitle = 'CYC 固件管理器';

enum NoticeKind { error, warning, success, info }

typedef FirmwareNotice = ({NoticeKind kind, String text, String? scope});

class FirmwareNotices extends ChangeNotifier {
  static const _duration = Duration(seconds: 3);
  static const _limit = 20;

  final _recent = <FirmwareNotice>[];
  FirmwareNotice? _current;
  Timer? _timer;

  FirmwareNotice? get current => _current;
  List<FirmwareNotice> get recent => List.unmodifiable(_recent);

  void show(FirmwareNotice notice) {
    _timer?.cancel();
    _current = notice;
    _recent.insert(0, notice);
    if (_recent.length > _limit) _recent.removeLast();
    _timer = Timer(_duration, dismiss);
    notifyListeners();
  }

  void dismiss() {
    _timer?.cancel();
    _timer = null;
    if (_current == null) return;
    _current = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }
}

class FirmwareNoticeArea extends StatelessWidget {
  const FirmwareNoticeArea({
    super.key,
    required this.notices,
    required this.body,
  });

  final FirmwareNotices notices;
  final Widget body;

  void _openHistory(BuildContext context, List<FirmwareNotice> recent) {
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('最近通知'),
        content: SizedBox(
          width: 540,
          child: recent.isEmpty
              ? const Text('本次运行还没有通知。')
              : ConstrainedBox(
                  constraints: BoxConstraints(
                    maxHeight: MediaQuery.sizeOf(context).height * 0.55,
                  ),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: recent.length,
                    separatorBuilder: (_, _) => const SizedBox(height: 8),
                    itemBuilder: (_, index) =>
                        NoticeBanner(notice: recent[index]),
                  ),
                ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('关闭'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 4),
          child: TextButton.icon(
            onPressed: () => _openHistory(context, notices.recent),
            icon: const Icon(Icons.notifications_outlined),
            label: const Text('最近通知'),
          ),
        ),
      ),
      Expanded(
        child: ListenableBuilder(
          listenable: notices,
          child: body,
          builder: (context, child) => Stack(
            fit: StackFit.expand,
            children: [
              child!,
              if (notices.current case final notice?)
                PositionedDirectional(
                  top: 0,
                  start: 20,
                  end: 20,
                  child: Align(
                    alignment: AlignmentDirectional.topEnd,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 460),
                      child: Material(
                        elevation: 6,
                        borderRadius: BorderRadius.circular(12),
                        child: NoticeBanner(
                          notice: notice,
                          onClose: notices.dismiss,
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    ],
  );
}

class NoticeBanner extends StatelessWidget {
  const NoticeBanner({super.key, required this.notice, this.onClose});

  final FirmwareNotice notice;
  final VoidCallback? onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final (title, icon, fill, ink) = switch (notice.kind) {
      NoticeKind.error => (
        '操作失败',
        Icons.error_outline,
        colors.errorContainer,
        colors.onErrorContainer,
      ),
      NoticeKind.warning => (
        '请注意',
        Icons.warning_amber_rounded,
        colors.tertiaryContainer,
        colors.onTertiaryContainer,
      ),
      NoticeKind.success => (
        '成功',
        Icons.check_circle_outline,
        colors.primaryContainer,
        colors.onPrimaryContainer,
      ),
      NoticeKind.info => (
        '提示',
        Icons.info_outline,
        colors.secondaryContainer,
        colors.onSecondaryContainer,
      ),
    };
    final details = SelectableText(
      notice.text,
      style: theme.textTheme.bodyMedium?.copyWith(color: ink),
    );
    return Semantics(
      container: true,
      liveRegion: onClose != null,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: ink.withValues(alpha: 0.30)),
        ),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(12, 4, 4, 4),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Icon(icon, size: 20, color: ink),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        notice.scope == null
                            ? title
                            : '$title · ${notice.scope}',
                        maxLines: onClose == null ? null : 2,
                        overflow: onClose == null
                            ? null
                            : TextOverflow.ellipsis,
                        style: theme.textTheme.titleSmall?.copyWith(color: ink),
                      ),
                      const SizedBox(height: 2),
                      if (onClose != null)
                        ConstrainedBox(
                          constraints: const BoxConstraints(maxHeight: 76),
                          child: SingleChildScrollView(child: details),
                        ),
                      if (onClose == null) details,
                    ],
                  ),
                ),
              ),
              if (onClose != null)
                IconButton(
                  tooltip: '关闭通知：$title',
                  color: ink,
                  onPressed: onClose,
                  icon: const Icon(Icons.close, size: 20),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class FirmwareBranchSelector extends StatelessWidget {
  const FirmwareBranchSelector({
    super.key,
    required this.branch,
    required this.onChanged,
  });

  final FirmwareBranch branch;
  final ValueChanged<FirmwareBranch>? onChanged;

  @override
  Widget build(BuildContext context) => SegmentedButton<FirmwareBranch>(
    segments: [
      for (final branch in FirmwareBranch.values)
        ButtonSegment(value: branch, label: Text(branch.label)),
    ],
    selected: {branch},
    onSelectionChanged: onChanged == null
        ? null
        : (value) => onChanged!(value.single),
  );
}

enum FirmwarePage {
  devices('设备固件', Icons.devices_outlined),
  inventory('固件库', Icons.inventory_2_outlined);

  const FirmwarePage(this.title, this.icon);

  final String title;
  final IconData icon;
}

class FirmwareDesktopScaffold extends StatefulWidget {
  const FirmwareDesktopScaffold({
    super.key,
    required this.body,
    required this.onManageToken,
    this.page,
    this.onPageChanged,
    this.appearance,
    this.updates,
    this.onDrawerChanged,
  });

  final Widget body;
  final VoidCallback? onManageToken;
  final FirmwarePage? page;
  final ValueChanged<FirmwarePage>? onPageChanged;
  final Widget? appearance;
  final Widget? updates;
  final ValueChanged<bool>? onDrawerChanged;

  @override
  State<FirmwareDesktopScaffold> createState() =>
      _FirmwareDesktopScaffoldState();
}

class _FirmwareDesktopScaffoldState extends State<FirmwareDesktopScaffold> {
  late final _version = _readVersion();

  Future<String> _readVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      final version = info.version.trim().split('+').first;
      return version.isEmpty ? '不可用' : version;
    } on PlatformException {
      return '不可用';
    } on MissingPluginException {
      return '不可用';
    }
  }

  Widget _sidebar({required bool inDrawer}) => Builder(
    builder: (context) {
      final theme = Theme.of(context);
      final colors = theme.colorScheme;
      return Material(
        color: colors.surfaceContainerLow,
        child: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 24, 16, 16),
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Row(
                  children: [
                    DecoratedBox(
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(10),
                        color: colors.primaryContainer,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(9),
                        child: Icon(
                          Icons.memory,
                          color: colors.onPrimaryContainer,
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        firmwareAppTitle,
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
              if (widget.page != null) ...[
                for (final page in FirmwarePage.values)
                  ListTile(
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    leading: Icon(page.icon),
                    title: Text(page.title),
                    selected: widget.page == page,
                    enabled: widget.onPageChanged != null,
                    onTap: widget.onPageChanged == null
                        ? null
                        : () {
                            if (inDrawer) Scaffold.of(context).closeDrawer();
                            widget.onPageChanged!(page);
                          },
                  ),
                const Divider(height: 28),
              ],
              ListTile(
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
                leading: const Icon(Icons.manage_accounts_outlined),
                title: const Text('Token 管理'),
                enabled: widget.onManageToken != null,
                onTap: widget.onManageToken == null
                    ? null
                    : () {
                        if (inDrawer) Scaffold.of(context).closeDrawer();
                        widget.onManageToken!();
                      },
              ),
              const Divider(height: 28),
              if (widget.appearance case final appearance?) ...[
                appearance,
                const Divider(height: 28),
              ],
              ListTile(
                leading: const Icon(Icons.info_outline),
                title: const Text('当前版本'),
                subtitle: FutureBuilder<String>(
                  future: _version,
                  builder: (context, snapshot) => Text(
                    snapshot.hasError ? '不可用' : snapshot.data ?? '正在读取…',
                  ),
                ),
              ),
              if (widget.updates case final updates?) updates,
            ],
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 780;
    final colors = Theme.of(context).colorScheme;
    return Scaffold(
      backgroundColor: colors.surface,
      appBar: wide
          ? null
          : AppBar(
              title: const Text(firmwareAppTitle),
              backgroundColor: colors.surfaceContainerLow,
            ),
      drawer: wide ? null : Drawer(child: _sidebar(inDrawer: true)),
      onDrawerChanged: widget.onDrawerChanged,
      body: Row(
        children: [
          if (wide) ...[
            SizedBox(width: 224, child: _sidebar(inDrawer: false)),
            const VerticalDivider(width: 1),
          ],
          Expanded(child: SafeArea(child: widget.body)),
        ],
      ),
    );
  }
}

class AppearanceSelector extends StatelessWidget {
  const AppearanceSelector({
    super.key,
    required this.mode,
    required this.onChanged,
    required this.problem,
  });

  final ThemeMode mode;
  final ValueChanged<ThemeMode>? onChanged;
  final String? problem;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      spacing: 8,
      children: [
        Text('外观', style: Theme.of(context).textTheme.titleSmall),
        SegmentedButton<ThemeMode>(
          expandedInsets: EdgeInsets.zero,
          showSelectedIcon: false,
          style: const ButtonStyle(
            padding: WidgetStatePropertyAll(
              EdgeInsets.symmetric(horizontal: 4),
            ),
          ),
          selected: {mode},
          segments: const [
            ButtonSegment(
              value: ThemeMode.system,
              label: Text('系统'),
              tooltip: '跟随系统',
            ),
            ButtonSegment(value: ThemeMode.light, label: Text('浅色')),
            ButtonSegment(value: ThemeMode.dark, label: Text('深色')),
          ],
          onSelectionChanged: onChanged == null
              ? null
              : (value) => onChanged!(value.single),
        ),
        if (problem case final text?)
          Semantics(
            liveRegion: true,
            child: Text(
              text,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
      ],
    ),
  );
}
