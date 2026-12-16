import 'package:material_ui/material_ui.dart';

import 'desktop_ui.dart';
import 'firmware.dart';

class FirmwareInventory extends StatefulWidget {
  const FirmwareInventory({
    super.key,
    required this.files,
    required this.search,
    required this.filter,
    required this.onFilterChanged,
    required this.onDownload,
    required this.onDelete,
    required this.onDownloadZip,
    required this.onDeleteBatch,
    this.deletionBlock,
  });

  final List<FirmwareBinary> files;
  final TextEditingController search;
  final FirmwareUsage? filter;
  final ValueChanged<FirmwareUsage?> onFilterChanged;
  final ValueChanged<FirmwareBinary>? onDownload;
  final ValueChanged<FirmwareBinary>? onDelete;
  final ValueChanged<List<FirmwareBinary>>? onDownloadZip;
  final ValueChanged<List<FirmwareBinary>>? onDeleteBatch;
  final String? deletionBlock;

  @override
  State<FirmwareInventory> createState() => _FirmwareInventoryState();
}

class _FirmwareInventoryState extends State<FirmwareInventory> {
  bool _selecting = false;
  final _selected = <String>{};
  final _selectAllFocus = FocusNode();
  final _enterSelectionFocus = FocusNode();

  List<FirmwareBinary> get _visible {
    final query = widget.search.text.trim().toLowerCase();
    return widget.files.where((file) {
      return (widget.filter == null || file.usage == widget.filter) &&
          file.filename.toLowerCase().contains(query);
    }).toList();
  }

  void _pruneSelection() {
    if (_selected.isEmpty) return;
    final visible = _visible.map((file) => file.filename).toSet();
    _selected.retainAll(visible);
  }

  @override
  void initState() {
    super.initState();
    widget.search.addListener(_pruneSelection);
  }

  @override
  void didUpdateWidget(FirmwareInventory oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.search != widget.search) {
      oldWidget.search.removeListener(_pruneSelection);
      widget.search.addListener(_pruneSelection);
    }
    _pruneSelection();
  }

  @override
  void dispose() {
    widget.search.removeListener(_pruneSelection);
    _selectAllFocus.dispose();
    _enterSelectionFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
      child: ValueListenableBuilder(
        valueListenable: widget.search,
        builder: (context, value, _) {
          final filtered = _visible;
          final selected = [
            for (final file in filtered)
              if (_selected.contains(file.filename)) file,
          ];
          final available = widget.onDownloadZip != null;
          final allSelected = selected.isNotEmpty && selected.length == filtered.length;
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
                      controller: widget.search,
                      decoration: InputDecoration(
                        labelText: '搜索固件文件名',
                        prefixIcon: const Icon(Icons.search),
                        border: const OutlineInputBorder(),
                        isDense: true,
                        suffixIcon: value.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: '清空搜索',
                                onPressed: widget.search.clear,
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
                          selected: widget.filter == usage,
                          onSelected: (_) => widget.onFilterChanged(usage),
                        ),
                    ],
                  ),
                ],
              ),
              if (widget.deletionBlock case final problem?)
                NoticeBanner(
                  notice: (kind: NoticeKind.info, text: problem, scope: null),
                ),
              _resultBar(theme, filtered, selected),
              if (filtered.isEmpty)
                Expanded(
                  child: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(widget.files.isEmpty ? '此分支没有固件文件。' : '没有符合当前条件的文件。'),
                        if (widget.files.isNotEmpty)
                          TextButton(
                            onPressed: () {
                              widget.search.clear();
                              widget.onFilterChanged(null);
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
                  child: _inventoryRow(
                    showActions: !_selecting,
                    selection: _selecting
                        ? Tooltip(
                            message: '全选当前搜索与筛选结果',
                            child: Checkbox(
                              semanticLabel: '全选当前搜索与筛选结果',
                              focusNode: _selectAllFocus,
                              tristate: true,
                              value: allSelected ? true : selected.isEmpty ? false : null,
                              onChanged: !available ? null : (_) {
                                setState(() {
                                  _selected.clear();
                                  if (!allSelected) {
                                    _selected.addAll(filtered.map((file) => file.filename));
                                  }
                                });
                              },
                            ),
                          )
                        : null,
                    cells: [
                    for (final label in ['文件名', '状态'])
                      Text(label, style: theme.textTheme.labelLarge),
                    Text(
                      '操作',
                      textAlign: TextAlign.end,
                      style: theme.textTheme.labelLarge,
                    ),
                    ],
                  ),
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

  Widget _resultBar(
    ThemeData theme,
    List<FirmwareBinary> filtered,
    List<FirmwareBinary> selected,
  ) {
    final colors = theme.colorScheme;
    final protected = selected.where((file) => file.deletionBlock != null).length;
    final reason = widget.deletionBlock != null
        ? '当前分支不可删除'
        : protected > 0
        ? '$protected 个不可删除项，请取消勾选。'
        : '仅选择当前筛选结果';
    final available = widget.onDownloadZip != null;
    void toggleSelection() {
      setState(() {
        _selecting = !_selecting;
        _selected.clear();
      });
      (_selecting ? _selectAllFocus : _enterSelectionFocus).requestFocus();
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: _selecting ? colors.surfaceContainerLow : null,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Stack(
          alignment: AlignmentDirectional.centerStart,
          children: [
            if (!_selecting)
              Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Text(
                      '显示 ${filtered.length} / ${widget.files.length} 个固件',
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                  OutlinedButton(
                    focusNode: _enterSelectionFocus,
                    onPressed: available && filtered.isNotEmpty
                        ? toggleSelection
                        : null,
                    child: const Text('多选'),
                  ),
                ],
              ),
            Visibility(
              visible: _selecting,
              maintainState: true,
              maintainAnimation: true,
              maintainSize: true,
              child: Row(
                spacing: 8,
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Semantics(
                          liveRegion: true,
                          child: Text(
                            '已选 ${selected.length} 个 · 当前结果 ${filtered.length} 个',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                        Tooltip(
                          message: reason,
                          child: Text(
                            reason,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall,
                          ),
                        ),
                      ],
                    ),
                  ),
                  Expanded(
                    flex: 2,
                    child: Wrap(
                      alignment: WrapAlignment.end,
                      spacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        TextButton(
                          onPressed: selected.isEmpty || !available
                              ? null
                              : () {
                                  setState(_selected.clear);
                                  _selectAllFocus.requestFocus();
                                },
                          child: const Text('清空'),
                        ),
                        OutlinedButton.icon(
                          onPressed: selected.isEmpty || !available
                              ? null
                              : () => widget.onDownloadZip!(selected),
                          icon: const Icon(Icons.download),
                          label: const Text('批量下载 ZIP'),
                        ),
                        TextButton.icon(
                          style: TextButton.styleFrom(
                            foregroundColor: colors.error,
                          ),
                          onPressed:
                              selected.isEmpty ||
                                  protected > 0 ||
                                  widget.deletionBlock != null ||
                                  widget.onDeleteBatch == null
                              ? null
                              : () => widget.onDeleteBatch!(selected),
                          icon: const Icon(Icons.delete_outline),
                          label: const Text('批量删除'),
                        ),
                        TextButton(
                          onPressed: available ? toggleSelection : null,
                          child: const Text('退出多选'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _fileRow(BuildContext context, FirmwareBinary file) {
    final theme = Theme.of(context);
    final usage = file.usage;
    final restriction = file.deletionBlock;
    final checked = _selected.contains(file.filename);
    return _inventoryRow(
      showActions: !_selecting,
      color: checked ? theme.colorScheme.secondaryContainer : null,
      selection: _selecting
          ? Checkbox(
              semanticLabel: '选择 ${file.filename}',
              value: checked,
              onChanged: widget.onDownloadZip == null ? null : (value) {
                setState(() {
                  if (value == true) {
                    _selected.add(file.filename);
                  } else {
                    _selected.remove(file.filename);
                  }
                });
              },
            )
          : null,
      cells: [
      Text(
        file.filename,
        style: theme.textTheme.bodyLarge?.copyWith(fontWeight: FontWeight.w600),
      ),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        spacing: 4,
        children: [
          _usageLabel(theme, usage),
          if (usage == FirmwareUsage.inUse)
            for (final reference in file.references)
              Text(
                '${reference.device} / ${reference.variant}',
                style: theme.textTheme.bodySmall,
              ),
          if (usage == FirmwareUsage.unused && restriction != null)
            Text(restriction, style: theme.textTheme.bodySmall)
        ],
      ),
      Wrap(
        alignment: WrapAlignment.end,
        spacing: 4,
        children: [
          OutlinedButton.icon(
            onPressed: widget.onDownload == null ? null : () => widget.onDownload!(file),
            icon: const Icon(Icons.download),
            label: const Text('下载'),
          ),
          SizedBox(
            width: 88,
            child: widget.deletionBlock == null && restriction == null
                ? TextButton.icon(
                    style: TextButton.styleFrom(
                      foregroundColor: theme.colorScheme.error,
                    ),
                    onPressed: widget.onDelete == null ? null : () => widget.onDelete!(file),
                    icon: const Icon(Icons.delete_outline),
                    label: const Text('删除'),
                  )
                : null,
          ),
        ],
      ),
      ],
    );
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

Widget _inventoryRow({
  required List<Widget> cells,
  required bool showActions,
  Widget? selection,
  Color? color,
}) => Container(
  color: color,
  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
  child: LayoutBuilder(
    builder: (context, constraints) {
      final width = constraints.maxWidth;
      return Row(
        crossAxisAlignment: CrossAxisAlignment.center,
        spacing: 12,
        children: [
          SizedBox(width: 36, height: 40, child: selection),
          Expanded(child: cells[0]),
          SizedBox(width: (width * .26).clamp(0.0, 176.0), child: cells[1]),
          SizedBox(
            width: (width * .32).clamp(0.0, 212.0),
            child: Visibility(
              visible: showActions,
              maintainState: true,
              maintainAnimation: true,
              maintainSize: true,
              child: cells[2],
            ),
          ),
        ],
      );
    },
  ),
);

Future<bool> confirmFirmwareDeletion(
  BuildContext context,
  FirmwareBranch branch,
  FirmwareBinary file,
) => confirmFirmwareBatchDeletion(context, branch, [file]);

Future<bool> confirmFirmwareBatchDeletion(
  BuildContext context,
  FirmwareBranch branch,
  List<FirmwareBinary> files,
) async {
  final production = branch == FirmwareBranch.main;
  final target = production ? '生产分支' : '测试分支';
  return await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(
            files.length == 1 ? '确认从$target删除固件？' : '确认从$target删除 ${files.length} 个固件？',
          ),
          scrollable: true,
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            spacing: 8,
            children: [
              for (final file in files)
                Text(file.filename, style: Theme.of(context).textTheme.titleSmall),
              Text('目标分支：${branch.label}'),
              const Text('仅从此分支的最新内容移除所列文件。其他分支、固件清单和 Git 历史不变。工具不提供撤销。'),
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
