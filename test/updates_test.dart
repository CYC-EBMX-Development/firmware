import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:firmware_tool/desktop_ui.dart';
import 'package:firmware_tool/firmware.dart';
import 'package:firmware_tool/update_ui.dart';
import 'package:firmware_tool/updates.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _token = 'github_pat_fixture';
const _assetHost = 'release-assets.githubusercontent.com';
const _bytes = [1, 2, 3, 4, 5];
const _notes = '新增：支持内部应用更新。\n修复：启动提示。';
final _digest = sha256.convert(_bytes).toString();

Map<String, Object?> _release(
  String version, {
  String? tag,
  bool draft = false,
  bool prerelease = false,
  String? digest,
  bool macos = false,
}) => {
  'tag_name': tag ?? 'tool-v$version',
  'draft': draft,
  'prerelease': prerelease,
  'body': _notes,
  'assets': [
    {
      'id': 42,
      'name': 'FirmwareTool-$version-windows-x64-Setup.exe',
      'size': _bytes.length,
      'digest': 'sha256:${digest ?? _digest}',
      'state': 'uploaded',
    },
    if (macos)
      {
        'id': 43,
        'name': 'FirmwareTool-$version-macos-arm64.dmg',
        'size': _bytes.length,
        'digest': 'sha256:$_digest',
        'state': 'uploaded',
      },
  ],
};

http.Response _json(
  List<Object?> items, {
  Map<String, String> headers = const {},
}) =>
    http.Response.bytes(utf8.encode(jsonEncode(items)), 200, headers: headers);

Matcher _problem(String message) => isA<FirmwareProblem>().having(
  (error) => error.message,
  'message',
  allOf(contains(message), isNot(contains(_token))),
);

void main() {
  late Directory directory;
  final current = AppVersion.parse('1.0.0+123', installed: true)!;

  setUp(
    () async =>
        directory = await Directory.systemTemp.createTemp('updates-test-'),
  );
  tearDown(() async => directory.delete(recursive: true));

  test('selects the highest stable tool version across pages and ignores build numbers', () async {
    final pages = <String>[];
    final updates = GitHubUpdates(
      MockClient((request) async {
        expect(request.url.host, 'api.github.com');
        expect(request.headers['authorization'], 'Bearer $_token');
        expect(request.followRedirects, isFalse);
        final page = request.url.queryParameters['page']!;
        pages.add(page);
        return page == '1'
            ? _json(
                [
                  _release('1.9.9'),
                  _release('8.0.0', draft: true),
                  _release('9.0.0', prerelease: true),
                  _release('30.0.0', tag: 'firmware-v30.0.0'),
                  _release('2.0.0', tag: 'tool-v2.0.0+1'),
                ],
                headers: {
                  'link': '<https://api.github.com/repositories/123/releases?page=2>; rel="next"',
                },
              )
            : _json([_release('1.10.0')]);
      }),
      directory,
      platform: UpdatePlatform.windowsX64,
    );
    final result = await updates.check(_token, current);
    expect(pages, ['1', '2']);
    expect(result.update?.version.toString(), '1.10.0');
    expect(result.update?.notes, _notes);
    expect(
      (await updates.check(
        _token,
        AppVersion.parse('1.10.0+9', installed: true)!,
      )),
      (published: true, update: null),
    );
  });

  test('distinguishes no release, authorization failure and a broken newer release', () async {
    var response = _json([_release('2.0.0', draft: true)]);
    final updates = GitHubUpdates(
      MockClient((_) async => response),
      directory,
      platform: UpdatePlatform.windowsX64,
    );
    expect(await updates.check(_token, current), (
      published: false,
      update: null,
    ));
    response = _json([_release('1.1.0'), _release('1.2.0', digest: 'bad')]);
    await expectLater(
      updates.check(_token, current),
      throwsA(_problem('新版 1.2.0')),
    );
    response = http.Response('private $_token', 404);
    await expectLater(
      updates.check(_token, current),
      throwsA(_problem('无法访问更新')),
    );
  });

  test('downloads a private asset through a trusted redirect without forwarding the PAT', () async {
    final progress = <int>[];
    final updates = GitHubUpdates(
      MockClient.streaming((request, _) async {
        expect(request.followRedirects, isFalse);
        if (request.url.host == _assetHost) {
          expect(request.headers['authorization'], isNull);
          return http.StreamedResponse(
            Stream.fromIterable([_bytes.sublist(0, 2), _bytes.sublist(2)]),
            200,
          );
        }
        expect(request.url.host, 'api.github.com');
        expect(request.headers['authorization'], 'Bearer $_token');
        if (request.url.path.endsWith('/assets/42')) {
          expect(request.headers['accept'], 'application/octet-stream');
          return http.StreamedResponse(
            const Stream.empty(),
            302,
            headers: {
              'location': 'https://$_assetHost/fixture?temporary=credential',
            },
          );
        }
        return http.StreamedResponse(
          Stream.value(utf8.encode(jsonEncode([_release('1.1.0')]))),
          200,
        );
      }),
      directory,
      platform: UpdatePlatform.windowsX64,
    );
    final release = (await updates.check(_token, current)).update!;
    final downloaded = await updates.download(
      _token,
      release,
      cancellation: UpdateCancellation(),
      onProgress: progress.add,
    );
    expect(progress, [2, 5]);
    expect(downloaded.file.path, endsWith(release.filename));
    expect(await downloaded.file.readAsBytes(), _bytes);
  });

  test(
    'macOS requires its own arm64 DMG on the highest stable release',
    () async {
      var releases = [_release('1.1.0', macos: true), _release('1.2.0')];
      final updates = GitHubUpdates(
        MockClient((request) async {
          if (request.url.path.endsWith('/assets/43')) {
            return http.Response.bytes(_bytes, 200);
          }
          return _json(releases);
        }),
        directory,
        platform: UpdatePlatform.macosArm64,
      );
      await expectLater(
        updates.check(_token, current),
        throwsA(_problem('新版 1.2.0 的安装包缺失')),
      );
      releases = [_release('1.2.0', macos: true)];
      final release = (await updates.check(_token, current)).update!;
      final update = await updates.download(
        _token,
        release,
        cancellation: UpdateCancellation(),
        onProgress: (_) {},
      );
      expect(
        update.file.uri.pathSegments.last,
        'FirmwareTool-1.2.0-macos-arm64.dmg',
      );
      expect(await update.file.readAsBytes(), _bytes);
    },
  );

  test('leaves no executable after an untrusted redirect, invalid bytes or cancellation', () async {
    var asset = http.Response(
      '',
      302,
      headers: {'location': 'https://example.invalid/fixture'},
    );
    final updates = GitHubUpdates(
      MockClient((request) async {
        expect(request.url.host, 'api.github.com');
        return request.url.path.endsWith('/assets/42')
            ? asset
            : _json([_release('1.1.0')]);
      }),
      directory,
      platform: UpdatePlatform.windowsX64,
    );
    final release = (await updates.check(_token, current)).update!;
    Future<DownloadedUpdate> download([UpdateCancellation? cancellation]) =>
        updates.download(
          _token,
          release,
          cancellation: cancellation ?? UpdateCancellation(),
          onProgress: (_) => cancellation?.cancel(),
        );
    await expectLater(download(), throwsA(_problem('不受信任')));
    expect(await directory.list().toList(), isEmpty);
    asset = http.Response.bytes([1, 2], 200);
    await expectLater(download(), throwsA(_problem('安装包大小与发布信息不符')));
    expect(await directory.list().toList(), isEmpty);
    asset = http.Response.bytes([1, 2, 3, 4, 0], 200);
    await expectLater(download(), throwsA(_problem('SHA-256')));
    expect(await directory.list().toList(), isEmpty);
    asset = http.Response.bytes(_bytes, 200);
    await expectLater(
      download(UpdateCancellation()),
      throwsA(isA<UpdateCancelled>()),
    );
    expect(await directory.list().toList(), isEmpty);
  });

  for (final platform in UpdatePlatform.values) {
    testWidgets(
      '${platform.name}: offer waits for idle, shows notes, and requires both install decisions',
      (tester) async {
        SharedPreferences.setMockInitialValues({});
        PackageInfo.setMockInitialValues(
          appName: 'CYC 固件管理',
          packageName: 'firmware_tool',
          version: '1.0.0',
          buildNumber: '123',
          buildSignature: '',
        );
        final updates = _WidgetUpdates(
          MockClient(
            (request) async => request.url.path.contains('/assets/')
                ? http.Response.bytes(_bytes, 200)
                : _json([_release('1.1.0', macos: true)]),
          ),
          directory,
          platform: platform,
        );
        await tester.runAsync(() => updates.prepare(current));
        final busy = ValueNotifier(true);
        addTearDown(busy.dispose);
        var installs = 0;
        await tester.pumpWidget(
          MaterialApp(
            home: ValueListenableBuilder(
              valueListenable: busy,
              builder: (_, busy, _) => FirmwareUpdates(
                token: _token,
                busy: busy,
                checksEnabled: true,
                service: updates,
                install: (_) async => installs++,
                builder: (sidebar, progress) => FirmwareDesktopScaffold(
                  onManageToken: null,
                  updates: sidebar,
                  body: progress ?? const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(updates.checks, 1);
        expect(find.text('更新内容'), findsNothing);
        unawaited(
          showDialog<void>(
            context: tester.element(find.byType(FirmwareDesktopScaffold)),
            builder: (context) => AlertDialog(
              title: const Text('正在编辑固件'),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('结束编辑'),
                ),
              ],
            ),
          ),
        );
        busy.value = false;
        await tester.pumpAndSettle();
        expect(find.text('更新内容'), findsNothing);
        await tester.tap(find.text('结束编辑'));
        await tester.pumpAndSettle();
        expect(find.text('发现新版本 1.1.0'), findsOneWidget);
        expect(find.text(_notes), findsOneWidget);
        expect(updates.downloads, 0);
        await tester.tap(find.text('下载更新'));
        await tester.pumpAndSettle();
        expect(updates.downloads, 1);
        expect(find.text('退出并安装'), findsNothing);
        expect(find.text('取消下载'), findsOneWidget);
        busy.value = true;
        updates.finishDownload();
        await tester.pumpAndSettle();
        expect(find.text('退出并安装'), findsNothing);
        busy.value = false;
        await tester.pumpAndSettle();
        expect(find.text('退出并安装'), findsOneWidget);
        expect(
          find.textContaining('磁盘映像'),
          platform == UpdatePlatform.macosArm64 ? findsOneWidget : findsNothing,
        );
        expect(
          find.textContaining('SmartScreen'),
          platform == UpdatePlatform.windowsX64 ? findsOneWidget : findsNothing,
        );
        await tester.tap(find.text('稍后'));
        await tester.pumpAndSettle();
        expect(installs, 0);
        await tester.ensureVisible(find.text('安装已下载的更新'));
        await tester.tap(find.text('安装已下载的更新'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('退出并安装'));
        await tester.pumpAndSettle();
        expect(installs, 1);
        expect(updates.downloads, 1);
      },
    );
  }

  testWidgets(
    'disabling startup checks persists but manual check stays available',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      PackageInfo.setMockInitialValues(
        appName: 'CYC 固件管理',
        packageName: 'firmware_tool',
        version: '1.0.0',
        buildNumber: '123',
        buildSignature: '',
      );
      var checks = 0;
      final updates = GitHubUpdates(
        MockClient((_) async {
          checks++;
          return _json([]);
        }),
        directory,
        platform: UpdatePlatform.windowsX64,
      );
      Widget home(String? token) => MaterialApp(
        home: FirmwareUpdates(
          token: token,
          busy: false,
          checksEnabled: true,
          service: updates,
          install: (_) async => fail('No installer should be launched'),
          builder: (sidebar, _) => FirmwareDesktopScaffold(
            onManageToken: null,
            updates: sidebar,
            body: const SizedBox.shrink(),
          ),
        ),
      );
      await tester.pumpWidget(home(null));
      await tester.pumpAndSettle();
      final toggle = find.widgetWithText(SwitchListTile, '自动检查更新');
      expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox.shrink());
      SharedPreferences.resetStatic();
      await tester.pumpWidget(home(_token));
      await tester.pumpAndSettle();
      expect(tester.widget<SwitchListTile>(toggle).value, isFalse);
      expect(checks, 0);
      await tester.ensureVisible(find.text('检查更新'));
      await tester.tap(find.text('检查更新'));
      await tester.pumpAndSettle();
      expect(checks, 1);
      expect(
        find.descendant(
          of: find.byType(AlertDialog),
          matching: find.text('尚未发布正式的工具版本。'),
        ),
        findsOneWidget,
      );
      await tester.tap(find.text('关闭'));
      await tester.pumpAndSettle();
      final checkLabel = find.text('检查更新');
      final badge = find.text('未发布');
      expect(tester.getCenter(badge).dy, tester.getCenter(checkLabel).dy);
      expect(find.byTooltip('尚未发布正式的工具版本。'), findsOneWidget);
    },
  );

  testWidgets(
    'development update controls still display manual results after resizing',
    (tester) async {
      SharedPreferences.setMockInitialValues({'updates.checkOnStartup': true});
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      var requests = 0;
      final updates = GitHubUpdates(
        MockClient((_) async {
          requests++;
          return _json([]);
        }),
        directory,
        platform: UpdatePlatform.macosArm64,
      );
      Widget home(String? token) => MaterialApp(
        home: FirmwareUpdates(
          token: token,
          busy: false,
          checksEnabled: false,
          service: updates,
          install: (_) async => fail('No installer should be launched'),
          builder: (sidebar, _) => FirmwareDesktopScaffold(
            onManageToken: null,
            updates: sidebar,
            body: const SizedBox.shrink(),
          ),
        ),
      );

      final toggle = find.widgetWithText(SwitchListTile, '自动检查更新');
      final check = find.text('检查更新');
      for (final token in [_token, null]) {
        tester.view.physicalSize = const Size(760, 600);
        await tester.pumpWidget(home(token));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(requests, 0);
        expect(tester.widget<SwitchListTile>(toggle).onChanged, isNull);
        expect(check, findsOneWidget);
        tester.view.physicalSize = const Size(1000, 600);
        await tester.pumpAndSettle();
        await tester.ensureVisible(check);
        await tester.tap(check);
        await tester.pumpAndSettle();
        expect(
          find.descendant(
            of: find.byType(AlertDialog),
            matching: find.text('当前是开发版本，不会检查更新。请使用正式版（Release）检查更新。'),
          ),
          findsOneWidget,
        );
        expect(requests, 0);
        await tester.tap(find.text('关闭'));
        await tester.pumpAndSettle();
      }
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getBool('updates.checkOnStartup'), isTrue);
    },
  );
}

class _WidgetUpdates extends GitHubUpdates {
  _WidgetUpdates(super.client, super.directory, {required super.platform});

  int checks = 0;
  int downloads = 0;
  late DownloadedUpdate _ready;
  final _finish = Completer<DownloadedUpdate>();

  Future<void> prepare(AppVersion current) async {
    final release = (await super.check(_token, current)).update!;
    _ready = await super.download(
      _token,
      release,
      cancellation: UpdateCancellation(),
      onProgress: (_) {},
    );
  }

  void finishDownload() => _finish.complete(_ready);

  @override
  Future<({bool published, UpdateRelease? update})> check(
    String token,
    AppVersion current,
  ) {
    checks++;
    return super.check(token, current);
  }

  @override
  Future<DownloadedUpdate> download(
    String token,
    UpdateRelease release, {
    required UpdateCancellation cancellation,
    required void Function(int received) onProgress,
  }) {
    downloads++;
    return _finish.future;
  }

  @override
  Future<void> discard(DownloadedUpdate update) async {}

  @override
  Future<void> pruneOldDownloads(DateTime now) async {}
}
