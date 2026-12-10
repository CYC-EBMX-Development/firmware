import 'package:material_ui/material_ui.dart';

import 'desktop_ui.dart';
import 'firmware.dart';

class FirmwareInventory extends StatelessWidget {
  const FirmwareInventory({
    super.key,
    required this.files,
    required this.search,
    required this.filter,
    required this.onFilterChanged,
    required this.onDownload,
    required this.onDelete,
    this.deletionBlock,
  });

  final List<FirmwareBinary> files;
  final TextEditingController search;
  final FirmwareUsage? filter;
  final ValueChanged<FirmwareUsage?> onFilterChanged;
  final ValueChanged<FirmwareBinary>? onDownload;
  final ValueChanged<FirmwareBinary>? onDelete;
  final String? deletionBlock;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      child: ValueListenableBuilder(
        valueListenable: search,
        builder: (context, value, _) {
          final query = value.text.trim().toLowerCase();
          final filtered = files.where((file) {
            return (filter == null || file.usage == filter) &&
                file.filename.toLowerCase().contains(query);
          }).toList();
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 10,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 8,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  SizedBox(
                    width: 340,
                    child: TextField(
                      controller: search,
                      decoration: InputDecoration(
                        labelText: '搜索固件文件名',
                        prefixIcon: const Icon(Icons.search),
                        border: const OutlineInputBorder(),
                        isDense: true,
                        suffixIcon: value.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清空搜索',
                                onPressed: search.clear,
                                icon: const Icon(Icons.close),
                              ),
                      ),
                    ),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final (label, usage) in [
                        ('全部', null),
                        ('在用', FirmwareUsage.inUse),
                        ('未使用', FirmwareUsage.unused),
                      ])
                        ChoiceChip(
                          label: Text(label),
                          selected: filter == usage,
                          onSelected: (_) => onFilterChanged(usage),
                        ),
                    ],
                  ),
                  Text(
                    '显示 ${filtered.length} / ${files.length} 个固件',
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
              if (deletionBlock case final problem?)
                NoticeBanner(
                  notice: (kind: NoticeKind.info, text: problem, scope: null),
                ),
              if (filtered.isEmpty)
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(files.isEmpty ? '此分支没有固件文件。' : '没有符合当前条件的文件。'),
                        if (files.isNotEmpty)
                          TextButton(
                            onPressed: () {
                              search.clear();
                              onFilterChanged(null);
                            },
                            child: const Text('清除筛选'),
                          ),
                      ],
                    ),
                  ),
                )
              else ...[
                ColoredBox(
                  color: theme.colorScheme.surfaceContainerLow,
                  child: _inventoryRow([
                    for (final label in ['文件名', '状态', '引用 / 限制'])
                      Text(label, style: theme.textTheme.labelLarge),
                    Text(
                      '操作',
                      textAlign: TextAlign.end,
                      style: theme.textTheme.labelLarge,
                    ),
                  ]),
                ),
                Expanded(
                  child: ListView.separated(
                    itemCount: filtered.length,
                    separatorBuilder: (_, _) => const Divider(height: 1),
                    itemBuilder: (context, index) =>
                        _fileRow(context, filtered[index]),
                  ),
                ),
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _fileRow(BuildContext context, FirmwareBinary file) {
    final theme = Theme.of(context);
    final restriction = file.deletionBlock;
    return _inventoryRow([
      Text(
        file.filename,
        style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
      _usageLabel(theme, file.usage),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final reference in file.references)
            Text('${reference.device} / ${reference.variant}'),
          if (restriction != null && file.usage != FirmwareUsage.inUse)
            Text(restriction, style: theme.textTheme.bodySmall)
          else if (restriction == null)
            const Text('无清单引用'),
        ],
      ),
      Wrap(
        alignment: WrapAlignment.end,
        spacing: 4,
        children: [
          OutlinedButton.icon(
            onPressed: onDownload == null ? null : () => onDownload!(file),
            icon: const Icon(Icons.download),
            label: const Text('下载'),
          ),
          SizedBox(
            width: 88,
            child: deletionBlock == null && restriction == null
                ? TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.error,
                    ),
                    onPressed: onDelete == null ? null : () => onDelete!(file),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('删除'),
                  )
                : null,
          ),
        ],
      ),
    ]);
  }
}

Widget _usageLabel(ThemeData theme, FirmwareUsage usage) {
  final colors = theme.colorScheme;
  final (label, fill, ink) = switch (usage) {
    FirmwareUsage.inUse => (
      '在用',
      colors.primaryContainer,
      colors.onPrimaryContainer,
    ),
    FirmwareUsage.unused => (
      '未使用',
      colors.surfaceContainerHigh,
      colors.onSurface,
    ),
    FirmwareUsage.unknown => (
      '引用无法确认',
      colors.tertiaryContainer,
      colors.onTertiaryContainer,
    ),
  };
  return Align(
    alignment: AlignmentDirectional.centerStart,
    child: DecoratedBox(
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(label, style: theme.textTheme.labelMedium?.copyWith(color: ink)),
      ),
    ),
  );
}

Widget _inventoryRow(List<Widget> cells) => Padding(
  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
  child: Row(
    crossAxisAlignment: CrossAxisAlignment.center,
    spacing: 12,
    children: [
      Expanded(flex: 5, child: cells[0]),
      Expanded(flex: 2, child: cells[1]),
      Expanded(flex: 3, child: cells[2]),
      Expanded(flex: 3, child: cells[3]),
    ],
  ),
);

Future<bool> confirmFirmwareDeletion(
  BuildContext context,
  FirmwareBranch branch,
  FirmwareBinary file,
) async {
  final production = branch == FirmwareBranch.main;
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(production ? '确认从生产分支删除固件？' : '确认从测试分支删除固件？'),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              Text(
                file.filename,
                style: Theme.of(context).textTheme.titleSmall,
              ),
              Text('目标分支：${branch.label}'),
              const Text('仅从此分支的最新内容移除此文件。其他分支、固件清单和 Git 历史不变。工具不提供撤销。'),
            ],
          ),
          actions: [
            TextButton(
              autofocus: true,
              onPressed: () => Navigator.pop(context, false),
              child: const Text('取消'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: Theme.of(context).colorScheme.error,
                foregroundColor: Theme.of(context).colorScheme.onError,
              ),
              onPressed: () => Navigator.pop(context, true),
              child: Text(production ? '从生产分支删除' : '从测试分支删除'),
            ),
          ],
        ),
      ) ??
      false;
}
