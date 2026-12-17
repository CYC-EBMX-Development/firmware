import 'dart:async';
import 'dart:convert';

import 'package:firmware_tool/firmware.dart';
import 'package:firmware_tool/github.dart';
import 'package:firmware_tool/main.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';

const _fine = 'github_pat_fixture';
const _classic = 'ghp_fixture';
const _repository = '$repositoryOwner/$repositoryName';
const _path = '/repos/$_repository';
const _testRef = '$_path/git/ref/heads/test';
const _storage = FlutterSecureStorage();
const _tokens = GitHubTokenStore(_storage);

http.Response _ok(Map<String, Object?> data) =>
    http.Response(jsonEncode(data), 200);

http.Response _defaultResponse(String path) => switch (path) {
  '/user' => _ok({'login': 'test-user', 'id': 42}),
  _path => _ok({
    'full_name': _repository,
    'permissions': {'push': true},
  }),
  _testRef => _ok({'ref': 'refs/heads/test'}),
  _ => fail('Unexpected HTTP endpoint $path'),
};

Matcher _problem(String message) => isA<FirmwareProblem>().having(
  (error) => error.message,
  'message',
  allOf(contains(message), isNot(contains(_classic)), isNot(contains(_fine))),
);

void main() {
  test(
    'uses either PAT only in read-only requests to the fixed repository',
    () async {
      for (final token in [_fine, _classic]) {
        final paths = <String>[];
        final auth = GitHubAuth(
          MockClient((request) async {
            expect(request.url.scheme, 'https');
            expect(request.url.host, 'api.github.com');
            expect(request.url.hasQuery, isFalse);
            expect(request.method, 'GET');
            expect(request.followRedirects, isFalse);
            expect(request.headers['authorization'], 'Bearer $token');
            paths.add(request.url.path);
            return _defaultResponse(request.url.path);
          }),
          _tokens,
        );
        final identity = await auth.verify(' $token\n');
        expect(identity.email, '42+test-user@users.noreply.github.com');
        expect(identity.token, token);
        expect(paths, ['/user', _path, _testRef]);
      }
    },
  );

  test(
    'rejects empty input and GitHub App credentials before sending a request',
    () async {
      final auth = GitHubAuth(
        MockClient((_) async => fail('Invalid input must not be sent')),
        _tokens,
      );
      await expectLater(auth.verify('  '), throwsA(_problem('请输入')));
      await expectLater(
        auth.verify('ghu_fixture'),
        throwsA(_problem('Classic Token')),
      );
    },
  );

  test('distinguishes expired credentials, SSO, limits and denied repository access', () async {
    var failedPath = '/user';
    var status = 401;
    var headers = <String, String>{};
    final auth = GitHubAuth(
      MockClient((request) async {
        if (request.url.path != failedPath) {
          return _defaultResponse(request.url.path);
        }
        if (status == 0) throw http.ClientException('Network unavailable');
        return http.Response(
          'Untrusted response with $_classic',
          status,
          headers: headers,
        );
      }),
      _tokens,
    );

    await expectLater(
      auth.verify(_classic),
      throwsA(allOf(isA<AuthorizationRequired>(), _problem('已过期或已撤销'))),
    );

    failedPath = _path;
    status = 403;
    headers = {'x-github-sso': 'required; url=https://example.invalid'};
    await expectLater(auth.verify(_classic), throwsA(_problem('配置 SSO')));

    headers = {'x-ratelimit-remaining': '0'};
    await expectLater(auth.verify(_classic), throwsA(_problem('稍后重试')));

    headers = {};
    await expectLater(
      auth.verify(_classic),
      throwsA(allOf(_problem('HTTP 403'), isNot(isA<GitHubUnavailable>()))),
    );
    failedPath = _testRef;
    status = 404;
    await expectLater(auth.verify(_classic), throwsA(_problem('HTTP 404')));

    status = 503;
    await expectLater(
      auth.verify(_classic),
      throwsA(allOf(_problem('HTTP 503'), isA<GitHubUnavailable>())),
    );
    status = 0;
    await expectLater(
      auth.verify(_classic),
      throwsA(allOf(_problem('无法连接 GitHub'), isA<GitHubUnavailable>())),
    );
  });

  test(
    'requires an explicit push permission from the target repository',
    () async {
      var repository = <String, Object?>{
        'full_name': _repository,
        'permissions': {'push': false},
      };
      final auth = GitHubAuth(
        MockClient(
          (request) async => switch (request.url.path) {
            _path => _ok(repository),
            _testRef => fail('Must not continue with unverified permissions'),
            _ => _defaultResponse(request.url.path),
          },
        ),
        _tokens,
      );
      await expectLater(auth.verify(_fine), throwsA(_problem('无法推送')));
      repository.remove('permissions');
      await expectLater(auth.verify(_fine), throwsA(_problem('未返回仓库推送权限')));
    },
  );

  test('failed replacement leaves the saved PAT intact; verified replacement can be read and cleared', () async {
    const oldDeviceKey = 'firmware-tool-device-token:fixture';
    FlutterSecureStorage.setMockInitialValues({
      oldDeviceKey: 'old-device-value',
    });
    expect(await _tokens.read(), isNull);
    final auth = GitHubAuth(
      MockClient((request) async {
        if (request.headers['authorization'] == 'Bearer ghp_revoked') {
          return http.Response('', 401);
        }
        return _defaultResponse(request.url.path);
      }),
      _tokens,
    );

    await auth.verifyAndSave(_fine);
    await expectLater(
      auth.verifyAndSave('ghp_revoked'),
      throwsA(isA<AuthorizationRequired>()),
    );
    expect(await _tokens.read(), _fine);
    await auth.verifyAndSave(_classic);
    final reopened = GitHubTokenStore(const FlutterSecureStorage());
    expect(await reopened.read(), _classic);
    await reopened.clear();
    expect(await _tokens.read(), isNull);
    expect(await _storage.read(key: oldDeviceKey), 'old-device-value');
  });

  testWidgets('the token dialog masks input and offers both creation links', (
    tester,
  ) async {
    final launched = <Object?>[];
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'launch');
      launched.add(call.arguments['url']);
      return false;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    String? submitted;
    var cleared = false;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () {
              showDialog<void>(
                context: context,
                builder: (_) => GitHubTokenDialog(
                  hasSavedToken: true,
                  login: 'test-user',
                  onSave: (token) async {
                    if (token == _classic) throw const FirmwareProblem('替换失败');
                    submitted = token;
                  },
                  onRetry: () async =>
                      fail('Verified token does not need retry'),
                  onClear: () async => cleared = true,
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
    final input = find.byType(TextField);
    expect(tester.widget<TextField>(input).obscureText, isTrue);
    expect(tester.widget<TextField>(input).controller?.text, isEmpty);
    final save = find.text('验证并保存');
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('请输入 GitHub Token。'), findsOneWidget);

    const creationLabels = [
      '创建 Fine-grained Token（推荐）',
      '创建 Classic Token（备选）',
    ];
    for (final label in creationLabels) {
      expect(find.text(label), findsNothing);
    }
    final guide = find.text('Token 创建指南');
    await tester.ensureVisible(guide);
    await tester.tap(guide);
    await tester.pumpAndSettle();
    for (final label in creationLabels) {
      final link = find.widgetWithText(TextButton, label);
      await tester.ensureVisible(link);
      await tester.tap(link);
      await tester.pumpAndSettle();
    }
    expect(launched, [
      'https://github.com/settings/personal-access-tokens/new',
      'https://github.com/settings/tokens/new',
    ]);
    expect(find.text('无法打开浏览器，请复制链接手动访问。'), findsOneWidget);
    await tester.ensureVisible(input);
    await tester.enterText(input, _classic);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('替换失败'), findsOneWidget);
    expect(find.text('已授权：test-user'), findsOneWidget);
    await tester.enterText(input, _fine);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(submitted, _fine);
    expect(find.byType(GitHubTokenDialog), findsNothing);

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    final clear = find.text('清除本机 Token');
    await tester.ensureVisible(clear);
    await tester.tap(clear);
    await tester.pumpAndSettle();
    expect(cleared, isFalse);
    await tester.tap(find.text('确认清除'));
    await tester.pumpAndSettle();
    expect(cleared, isTrue);
    expect(find.text('尚未配置 GitHub Token。'), findsOneWidget);
  });

  testWidgets('the token dialog keeps its actions visible in a narrow window', (
    tester,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(340, 420);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.view.resetPhysicalSize);
    var verification = Completer<void>();
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.dark(),
        builder: (context, child) => MediaQuery(
          data: MediaQuery.of(context)
              .copyWith(textScaler: const TextScaler.linear(1.25)),
          child: child!,
        ),
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showDialog<void>(
              context: context,
              builder: (_) => GitHubTokenDialog(
                hasSavedToken: true,
                login: null,
                onSave: (_) async => fail('No token was submitted'),
                onRetry: () => verification.future,
                onClear: () async => fail('No token was cleared'),
              ),
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('已保存 · 待验证'), findsOneWidget);
    final retry = find.text('重新验证');
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pump();
    final save = find.widgetWithText(FilledButton, '验证并保存');
    expect(tester.widget<FilledButton>(save).onPressed, isNull);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    verification.completeError(const FirmwareProblem('已有 Token 已失效'));
    await tester.pumpAndSettle();
    expect(find.text('已有 Token 已失效'), findsOneWidget);
    final input = tester.widget<TextField>(find.byType(TextField));
    expect(input.decoration?.errorText, isNull);

    final guide = find.text('Token 创建指南');
    await tester.ensureVisible(guide);
    await tester.tap(guide);
    await tester.pumpAndSettle();
    final classic = find.text('创建 Classic Token（备选）');
    expect(classic.hitTestable(), findsNothing);
    final title = find.text('Token 管理');
    final titlePosition = tester.getCenter(title);
    final savePosition = tester.getCenter(save);
    await tester.ensureVisible(classic);
    await tester.pumpAndSettle();
    expect(classic.hitTestable(), findsOneWidget);
    expect(tester.getCenter(title), titlePosition);
    expect(tester.getCenter(save), savePosition);
    expect(save.hitTestable(), findsOneWidget);
    await tester.tap(save);
    await tester.pumpAndSettle();
    expect(find.text('请输入 GitHub Token。').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
    verification = Completer<void>();
    await tester.ensureVisible(retry);
    await tester.tap(retry);
    await tester.pump();
    expect(title, findsOneWidget);
    verification.complete();
    await tester.pumpAndSettle();
    expect(title, findsNothing);
  });
}
