import 'package:firmware_tool/desktop_ui.dart';
import 'package:firmware_tool/firmware.dart';
import 'package:firmware_tool/main.dart';
import 'package:firmware_tool/workspace.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets('the app does not show the Flutter debug banner', (tester) async {
    await tester.pumpWidget(const FirmwareTool());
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

      Brightness brightness() => Theme.of(
        tester.element(find.byType(FirmwareDesktopScaffold)),
      ).brightness;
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
        appName: 'CYC 固件管理',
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
