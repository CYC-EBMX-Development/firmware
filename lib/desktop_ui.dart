import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';

import 'firmware.dart';

enum NoticeKind { error, warning, success, info }

typedef FirmwareNotice = ({NoticeKind kind, String text});

class NoticeBanner extends StatelessWidget {
  const NoticeBanner({super.key, required this.notice, required this.onClose});

  final FirmwareNotice notice;
  final VoidCallback onClose;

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
    return Semantics(
      container: true,
      liveRegion: true,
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
                        title,
                        style: theme.textTheme.titleSmall?.copyWith(color: ink),
                      ),
                      const SizedBox(height: 2),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 76),
                        child: SingleChildScrollView(
                          child: SelectableText(
                            notice.text,
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: ink,
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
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

class FirmwareDesktopScaffold extends StatefulWidget {
  const FirmwareDesktopScaffold({
    super.key,
    required this.body,
    required this.onManageToken,
    this.appearance,
  });

  final Widget body;
  final VoidCallback? onManageToken;
  final Widget? appearance;

  @override
  State<FirmwareDesktopScaffold> createState() =>
      _FirmwareDesktopScaffoldState();
}

class _FirmwareDesktopScaffoldState extends State<FirmwareDesktopScaffold> {
  late final _version = _readVersion();

  Future<String> _readVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return info.version.trim().isEmpty ? '不可用' : info.version;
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
                        'CYC 固件管理',
                        style: theme.textTheme.titleMedium,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 24),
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
              title: const Text('CYC 固件管理'),
              backgroundColor: colors.surfaceContainerLow,
            ),
      drawer: wide ? null : Drawer(child: _sidebar(inDrawer: true)),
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
  Widget build(BuildContext context) => ListTile(
    leading: const Icon(Icons.brightness_6_outlined),
    title: const Text('外观'),
    subtitle: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        DropdownButton<ThemeMode>(
          isExpanded: true,
          value: mode,
          items: const [
            DropdownMenuItem(value: ThemeMode.system, child: Text('跟随系统')),
            DropdownMenuItem(value: ThemeMode.light, child: Text('浅色')),
            DropdownMenuItem(value: ThemeMode.dark, child: Text('深色')),
          ],
          onChanged: onChanged == null
              ? null
              : (value) {
                  if (value != null) onChanged!(value);
                },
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
