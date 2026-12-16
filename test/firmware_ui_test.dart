import 'package:firmware_tool/desktop_ui.dart';
import 'package:firmware_tool/firmware.dart';
import 'package:firmware_tool/firmware_inventory_ui.dart';
import 'package:firmware_tool/main.dart';
import 'package:firmware_tool/workspace.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const archived = FirmwareBinary(
    filename: 'archived.BIN',
    objectId: 'archive',
    references: [],
    reservedByDraft: false,
    ambiguousReference: false,
  );
  const active = FirmwareBinary(
    filename: 'current.bin',
    objectId: 'active',
    references: [
      (device: 'Controller', variant: 'Normal'),
      (device: 'Controller', variant: 'Pro'),
    ],
    reservedByDraft: false,
    ambiguousReference: false,
  );

  testWidgets('firmware management keeps branch context and filters files', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final search = TextEditingController();
    addTearDown(search.dispose);
    var page = FirmwarePage.devices;
    var branch = FirmwareBranch.test;
    FirmwareUsage? filter;
    FirmwareBinary? downloaded;
    List<FirmwareBinary>? exported;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) => FirmwareDesktopScaffold(
            onManageToken: null,
            page: page,
            onPageChanged: (value) => setState(() => page = value),
            body: Column(
              children: [
                FirmwareBranchSelector(
                  branch: branch,
                  onChanged: (value) => setState(() => branch = value),
                ),
                if (page == FirmwarePage.inventory)
                  Expanded(
                    child: FirmwareInventory(
                      key: ValueKey(branch),
                      files: branch == FirmwareBranch.test
                          ? [active, archived]
                          : [archived],
                      search: search,
                      filter: filter,
                      onFilterChanged: (value) =>
                          setState(() => filter = value),
                      onDownload: (file) => downloaded = file,
                      onDelete: (_) {},
                      onDownloadZip: (files) => exported = files,
                      onDeleteBatch: branch == FirmwareBranch.test
                          ? (_) {}
                          : null,
                      deletionBlock: branch == FirmwareBranch.main
                          ? '本地快照可下载，同步成功后才能删除固件。'
                          : null,
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.widgetWithText(ListTile, '固件库'));
    await tester.pumpAndSettle();
    expect(find.text('引用 / 限制'), findsNothing);
    expect(find.text('无清单引用'), findsNothing);
    final inUseLabel = find.descendant(
      of: find.byType(ListView),
      matching: find.text('在用'),
    );
    final statusX = tester.getTopLeft(find.text('状态')).dx;
    final statusBottom = tester.getRect(inUseLabel).bottom;
    for (final reference in ['Controller / Normal', 'Controller / Pro']) {
      final bounds = tester.getRect(find.text(reference));
      expect(bounds.left, statusX);
      expect(bounds.top, greaterThan(statusBottom));
    }
    expect(find.text('清单引用，不可删除'), findsNothing);
    expect(find.text('删除'), findsOneWidget);
    expect(find.text('显示 2 / 2 个固件'), findsOneWidget);
    final selectAll = find.byTooltip('全选当前搜索与筛选结果');
    final batchDownload = find.widgetWithText(OutlinedButton, '批量下载 ZIP');
    final batchDelete = find.widgetWithText(TextButton, '批量删除');
    final header = find.text('文件名');
    final headerPosition = tester.getTopLeft(header);
    final filePosition = tester.getTopLeft(find.text(archived.filename));
    final singleLineHeight = tester.getSize(find.text('多选')).height;
    final rowDownload = find.text('下载').hitTestable();
    final rowDelete = find.text('删除').hitTestable();
    expect(rowDownload, findsNWidgets(2));
    expect(rowDelete, findsOneWidget);
    expect(selectAll, findsNothing);
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    expect(rowDownload, findsNothing);
    expect(rowDelete, findsNothing);
    expect(tester.getSize(find.text('退出多选')).height, singleLineHeight);
    expect(tester.getTopLeft(header), headerPosition);
    expect(tester.widget<OutlinedButton>(batchDownload).onPressed, isNull);
    final clear = find.widgetWithText(TextButton, '清空');
    final exit = find.widgetWithText(TextButton, '退出多选');
    final actionCenters = [
      for (final button in [clear, batchDownload, batchDelete, exit])
        tester.getCenter(button),
    ];
    for (var i = 1; i < actionCenters.length; i++) {
      expect(actionCenters[i].dx, greaterThan(actionCenters[i - 1].dx));
      expect(actionCenters[i].dy, actionCenters.first.dy);
    }
    await tester.tap(selectAll);
    await tester.pumpAndSettle();
    expect(find.text('已选 2 个 · 当前结果 2 个'), findsOneWidget);
    expect(tester.getTopLeft(find.text(archived.filename)), filePosition);
    expect(tester.widget<TextButton>(batchDelete).onPressed, isNull);
    await tester.tap(batchDownload);
    expect(exported, [active, archived]);
    await tester.tap(find.widgetWithText(ChoiceChip, '未使用'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个 · 当前结果 1 个'), findsOneWidget);
    expect(tester.widget<TextButton>(batchDelete).onPressed, isNotNull);
    await tester.tap(find.widgetWithText(ChoiceChip, '全部'));
    await tester.pumpAndSettle();
    expect(find.text('已选 1 个 · 当前结果 2 个'), findsOneWidget);
    await tester.tap(find.text('退出多选'));
    await tester.pumpAndSettle();
    expect(selectAll, findsNothing);
    expect(rowDownload, findsNWidgets(2));
    expect(rowDelete, findsOneWidget);
    expect(tester.getTopLeft(header), headerPosition);
    expect(tester.getTopLeft(find.text(archived.filename)), filePosition);
    final clearSearch = find.byTooltip('清空搜索');
    expect(clearSearch, findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, '在用'));
    await tester.pumpAndSettle();
    expect(find.text(active.filename), findsOneWidget);
    expect(find.text('下载'), findsOneWidget);
    expect(find.text('删除'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, '未使用'));
    await tester.enterText(find.byType(TextField), 'ARCH');
    await tester.pumpAndSettle();
    expect(find.text('current.bin'), findsNothing);
    expect(find.textContaining('Controller /'), findsNothing);
    expect(find.text(archived.filename), findsOneWidget);
    expect(find.text('显示 1 / 2 个固件'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pumpAndSettle();
    expect(find.text('没有符合当前条件的文件。'), findsOneWidget);
    expect(find.text('显示 0 / 2 个固件'), findsOneWidget);
    await tester.tap(clearSearch);
    await tester.pumpAndSettle();
    expect(search.text, isEmpty);
    expect(clearSearch, findsNothing);
    expect(find.text(archived.filename), findsOneWidget);
    expect(find.text(active.filename), findsNothing);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pumpAndSettle();
    await tester.tap(find.text('清除筛选'));
    await tester.pumpAndSettle();
    expect(find.text(active.filename), findsOneWidget);
    expect(find.text('显示 2 / 2 个固件'), findsOneWidget);
    await tester.tap(find.text('多选'));
    await tester.pumpAndSettle();
    await tester.tap(selectAll);
    await tester.tap(find.text('main · 生产'));
    await tester.pumpAndSettle();
    expect(find.text(active.filename), findsNothing);
    expect(find.text('本地快照可下载，同步成功后才能删除固件。'), findsOneWidget);
    expect(find.text('删除'), findsNothing);
    expect(selectAll, findsNothing);
    expect(find.text('多选'), findsOneWidget);
    await tester.tap(find.text('下载'));
    expect(downloaded, archived);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'desktop inventory keeps filename and actions readable in dark mode',
    (tester) async {
      tester.view.physicalSize = const Size(1280, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final search = TextEditingController();
      addTearDown(search.dispose);
      const draft = FirmwareBinary(
        filename:
            'controller-regional-production-configuration-'
            'motor-calibration-revision-20261201-factory-build.bin',
        objectId: 'draft',
        references: [],
        reservedByDraft: true,
        ambiguousReference: false,
      );
      const uncertain = FirmwareBinary(
        filename: 'uncertain.bin',
        objectId: 'uncertain',
        references: [],
        reservedByDraft: false,
        ambiguousReference: true,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(),
          home: FirmwareDesktopScaffold(
            onManageToken: null,
            body: FirmwareInventory(
              files: const [draft, archived, uncertain],
              search: search,
              filter: null,
              onFilterChanged: (_) {},
              onDownload: (_) {},
              onDelete: (_) {},
              onDownloadZip: (_) {},
              onDeleteBatch: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final searchBounds = tester.getRect(find.byType(TextField));
      final filterBounds = tester.getRect(
        find.widgetWithText(ChoiceChip, '全部'),
      );
      final countBounds = tester.getRect(find.text('显示 3 / 3 个固件'));
      expect(searchBounds.right, lessThan(filterBounds.left));
      expect(countBounds.top, greaterThan(filterBounds.bottom));
      final filenameColumn = tester.getRect(find.text('文件名'));
      final statusColumn = tester.getRect(find.text('状态'));
      final actionsColumn = tester.getRect(find.text('操作'));
      expect(filenameColumn.width, greaterThan(statusColumn.width * 2));
      expect(filenameColumn.width, greaterThan(actionsColumn.width * 2));
      expect(
        tester.getSize(find.text(draft.filename)).height,
        greaterThan(tester.getSize(find.text(archived.filename)).height),
      );
      expect(find.text('草稿占用，不可删除'), findsOneWidget);
      expect(find.text('引用无法确认'), findsOneWidget);
      final delete = find.widgetWithText(TextButton, '删除');
      expect(delete, findsOneWidget);
      expect(
        find.descendant(
          of: delete,
          matching: find.byIcon(Icons.delete_outline),
        ),
        findsOneWidget,
      );
      final downloads = find.widgetWithText(OutlinedButton, '下载');
      expect(downloads, findsNWidgets(3));
      expect(
        find.descendant(of: downloads, matching: find.byIcon(Icons.download)),
        findsNWidgets(3),
      );
      final firstDownloadX = tester.getCenter(downloads.first).dx;
      expect(tester.getCenter(downloads.at(1)).dx, firstDownloadX);
      expect(tester.getCenter(downloads.last).dx, firstDownloadX);
      final download = downloads.at(1);
      expect(
        tester.getRect(download).right,
        lessThan(tester.getRect(delete).left),
      );
      expect(tester.getCenter(download).dy, tester.getCenter(delete).dy);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'production deletion names the file and defaults to keyboard cancellation',
    (tester) async {
      bool? confirmed;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                confirmed = await confirmFirmwareDeletion(
                  context,
                  FirmwareBranch.main,
                  archived,
                );
              },
              child: const Text('删除'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('删除'));
      await tester.pumpAndSettle();
      expect(find.text('目标分支：main · 生产'), findsOneWidget);
      expect(find.text(archived.filename), findsOneWidget);
      expect(find.text('从生产分支删除'), findsOneWidget);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(confirmed, isFalse);
      expect(find.byType(AlertDialog), findsNothing);
    },
  );

  testWidgets('the app shows its display name without a debug banner', (
    tester,
  ) async {
    await tester.pumpWidget(const FirmwareTool());
    expect(
      tester.widget<MaterialApp>(find.byType(MaterialApp)).title,
      'CYC 固件管理器',
    );
    expect(find.byType(CheckedModeBanner), findsNothing);
  });

  testWidgets(
    'a production date that is too early stays in the form for correction',
    (tester) async {
      FirmwareVersionSelection? saved;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                saved = await showDialog<FirmwareVersionSelection>(
                  context: context,
                  builder: (_) => const FirmwareVersionDialog(
                    version: '20261126',
                    productionVersion: '20261125',
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      final field = find.byType(TextFormField);
      await tester.enterText(field, '20261124');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.text('main 的版本日期必须晚于 20261125。'), findsOneWidget);
      expect(saved, isNull);
      await tester.enterText(field, '20261127');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(saved, (version: '20261127', filename: null));
    },
  );

  testWidgets(
    'appearance follows the system by default and restores explicit choices',
    (tester) async {
      final dispatcher = tester.binding.platformDispatcher;
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      addTearDown(dispatcher.clearPlatformBrightnessTestValue);
      const channel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'fixture-storage-error');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      Brightness brightness() =>
          Theme.of(tester.element(find.byType(FirmwareDesktopScaffold)))
              .brightness;
      Future<void> select(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tester.pumpWidget(const FirmwareTool());
      await tester.pumpAndSettle();
      expect(find.text('系统'), findsOneWidget);
      expect(brightness(), Brightness.dark);
      await select('浅色');
      expect(brightness(), Brightness.light);

      await tester.pumpWidget(const SizedBox.shrink());
      SharedPreferences.resetStatic();
      await tester.pumpWidget(const FirmwareTool());
      await tester.pumpAndSettle();
      expect(find.text('浅色'), findsOneWidget);
      expect(brightness(), Brightness.light);

      dispatcher.platformBrightnessTestValue = Brightness.light;
      await tester.pumpAndSettle();
      await select('深色');
      expect(brightness(), Brightness.dark);
      await select('系统');
      expect(brightness(), Brightness.light);
      dispatcher.platformBrightnessTestValue = Brightness.dark;
      await tester.pumpAndSettle();
      expect(brightness(), Brightness.dark);

      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(340, 500);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      await tester.pumpAndSettle();
      await tester.tap(find.byType(DrawerButton));
      await tester.pumpAndSettle();
      await select('浅色');
      expect(brightness(), Brightness.light);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'startup errors use the top notice area and stay in history after closing',
    (tester) async {
      const channel = MethodChannel(
        'plugins.it_nomads.com/flutter_secure_storage',
      );
      final messenger = tester.binding.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (_) async {
        throw PlatformException(code: 'fixture-storage-error');
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await tester.pumpWidget(const FirmwareTool());
      await tester.pumpAndSettle();

      final close = find.byTooltip('关闭通知：操作失败');
      expect(
        find.descendant(of: find.byType(FirmwareNoticeArea), matching: close),
        findsOneWidget,
      );
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(close, findsNothing);
      await tester.tap(find.text('最近通知'));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('fixture-storage-error', findRichText: true),
        findsOneWidget,
      );
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('重新检查 Git 和本地授权'));
      await tester.pumpAndSettle();
      expect(close, findsOneWidget);
    },
  );

  testWidgets(
    'wide sidebar and narrow drawer show the package version without moving branch controls',
    (tester) async {
      PackageInfo.setMockInitialValues(
        appName: 'CYC Firmware Manager',
        packageName: 'firmware_tool',
        version: '2.7.4',
        buildNumber: '12',
        buildSignature: '',
      );
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1024, 600);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var tokenOpens = 0;
      var branch = FirmwareBranch.test;
      await tester.pumpWidget(
        MaterialApp(
          home: StatefulBuilder(
            builder: (context, setState) => FirmwareDesktopScaffold(
              onManageToken: () => tokenOpens++,
              body: Center(
                child: FirmwareBranchSelector(
                  branch: branch,
                  onChanged: (value) => setState(() => branch = value),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('2.7.4'), findsOneWidget);
      expect(find.text('CYC 固件管理器'), findsOneWidget);
      expect(find.text('版本升级'), findsNothing);
      final token = find.widgetWithText(ListTile, 'Token 管理');
      final main = find.text('main · 生产');
      expect(tester.getCenter(token).dx, lessThan(tester.getCenter(main).dx));
      await tester.tap(token);
      await tester.tap(main);
      await tester.pumpAndSettle();
      expect(branch, FirmwareBranch.main);
      expect(tokenOpens, 1);

      tester.view.physicalSize = const Size(340, 500);
      await tester.pumpAndSettle();
      expect(main, findsOneWidget);
      expect(token, findsNothing);
      expect(
        find.descendant(
          of: find.byType(AppBar),
          matching: find.text('CYC 固件管理器'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.byType(DrawerButton));
      await tester.pumpAndSettle();
      expect(find.text('2.7.4'), findsOneWidget);
      expect(
        find.descendant(of: find.byType(Drawer), matching: main),
        findsNothing,
      );
      await tester.tap(token);
      await tester.pumpAndSettle();
      expect(tokenOpens, 2);
      expect(token, findsNothing);
      expect(find.byType(FirmwareBranchSelector), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'a changed row shows the pending values and acts on that row at narrow widths',
    (tester) async {
      const change = (
        kind: EditKind.update,
        target: (device: 'Controller', variant: 'Normal'),
        filename: 'new.bin',
        binaryId: 'binary',
        version: '20261126',
        baseRevision: 'old',
        pendingCommit: null,
      );
      const entry = FirmwareEntry({
        'url': 'previous-firmware-filename-that-wraps-in-a-narrow-window.bin',
        'latest': '20261125',
      });
      final actions = <String>[];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: SizedBox(
              width: 250,
              child: ListView(
                children: [
                  for (final (variant, pending) in [
                    ('Normal', change),
                    ('Pro', null),
                  ])
                    FirmwareEntryRow(
                      variant: variant,
                      current: entry,
                      change: pending,
                      status: WorkspaceStatus.current,
                      outOfDate: false,
                      onFirmware: () => actions.add('firmware $variant'),
                      onDate: () => actions.add('date $variant'),
                      onPublish: () => actions.add('publish $variant'),
                      onDiscard: () => actions.add('discard $variant'),
                    ),
                ],
              ),
            ),
          ),
        ),
      );

      expect(tester.takeException(), isNull);
      expect(find.text('未发布'), findsOneWidget);
      expect(find.text('待发布：20261126 · new.bin'), findsOneWidget);
      expect(find.text('修改固件'), findsNWidgets(2));
      expect(find.text('修改日期'), findsNWidgets(2));
      for (final (label, last) in [
        ('修改固件', false),
        ('修改日期', true),
        ('上传', false),
        ('撤销更改', false),
      ]) {
        final button = last ? find.text(label).last : find.text(label).first;
        await tester.ensureVisible(button);
        await tester.pumpAndSettle();
        await tester.tap(button);
      }
      expect(actions, [
        'firmware Normal',
        'date Pro',
        'publish Normal',
        'discard Normal',
      ]);
    },
  );

  testWidgets(
    'floating notices do not shift content and replacements get three full seconds',
    (tester) async {
      const FirmwareChange change = (
        kind: EditKind.update,
        target: (device: 'Controller', variant: 'Normal'),
        filename: 'new.bin',
        binaryId: 'binary',
        version: '20261126',
        baseRevision: 'old',
        pendingCommit: null,
      );
      final notices = FirmwareNotices();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: FirmwareNoticeArea(
              notices: notices,
              body: const Column(
                children: [
                  Text('本地快照'),
                  FirmwareEntryRow(
                    variant: 'Normal',
                    current: null,
                    change: change,
                    status: WorkspaceStatus.current,
                    outOfDate: false,
                    onFirmware: null,
                    onDate: null,
                    onPublish: null,
                    onDiscard: null,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
      final banner = find.byType(NoticeBanner);
      final status = find.text('本地快照');
      final row = find.byType(FirmwareEntryRow);
      final statusBounds = tester.getRect(status);
      final rowBounds = tester.getRect(row);
      notices.show((
        kind: NoticeKind.error,
        text: '分支同步失败',
        scope: 'test · 测试',
      ));
      await tester.pump();
      expect(tester.getRect(status), statusBounds);
      expect(tester.getRect(row), rowBounds);
      final position = tester.getTopLeft(banner);
      await tester.pump(const Duration(seconds: 2));
      notices.show((
        kind: NoticeKind.warning,
        text: '需重新审阅',
        scope: 'test · 测试 · Controller / Normal',
      ));
      await tester.pump();
      expect(banner, findsOneWidget);
      expect(tester.getTopLeft(banner), position);
      expect(tester.getRect(row), rowBounds);
      expect(
        find.text('请注意 · test · 测试 · Controller / Normal'),
        findsOneWidget,
      );
      await tester.pump(const Duration(milliseconds: 2999));
      expect(banner, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 1));
      expect(banner, findsNothing);
      expect(tester.getRect(status), statusBounds);
      expect(tester.getRect(row), rowBounds);
      final upload = find.widgetWithText(FilledButton, '上传');
      expect(tester.widget<FilledButton>(upload).onPressed, isNull);
      expect(notices.recent.map((notice) => notice.text), ['需重新审阅', '分支同步失败']);
      for (var index = 0; index < 21; index++) {
        notices.show((kind: NoticeKind.info, text: '$index', scope: null));
      }
      expect(notices.recent.map((notice) => notice.text), [
        for (var index = 20; index > 0; index--) '$index',
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      notices.dispose();
    },
  );

  testWidgets(
    'upload can rename the firmware without silently changing the version date',
    (tester) async {
      FirmwareVersionSelection? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                selected = await showDialog<FirmwareVersionSelection>(
                  context: context,
                  builder: (_) => const FirmwareVersionDialog(
                    filename: 'sample-261127.bin',
                    version: '',
                  ),
                );
              },
              child: const Text('Open'),
            ),
          ),
        ),
      );
      final filename = find.widgetWithText(TextFormField, '发布文件名');
      final date = find.widgetWithText(TextFormField, '版本日期（YYYYMMDD）');
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      expect(find.text('20261127'), findsOneWidget);
      expect(find.text('sample-261127.bin'), findsOneWidget);
      expect(FocusManager.instance.primaryFocus?.hasFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(filename, findsNothing);
      expect(selected, isNull);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(filename, '../renamed.bin');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(find.textContaining('文件名不兼容'), findsOneWidget);
      expect(selected, isNull);
      await tester.enterText(filename, 'renamed-261128.bin');
      await tester.pumpAndSettle();
      expect(find.text('20261127'), findsOneWidget);
      await tester.tap(find.text('使用识别日期 20261128'));
      await tester.pumpAndSettle();
      expect(find.text('20261128'), findsOneWidget);
      await tester.enterText(date, '20261129');
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(selected, (version: '20261129', filename: 'renamed-261128.bin'));
    },
  );
}
