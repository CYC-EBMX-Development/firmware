import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import 'firmware.dart';

const repositoryOwner = 'CYC-EBMX-Development';
const repositoryName = 'firmware';
const repositoryUrl = 'https://github.com/$repositoryOwner/$repositoryName.git';
const _repository = '$repositoryOwner/$repositoryName';
final _patFormat = RegExp(r'^(?:github_pat_|ghp_)[A-Za-z0-9_]+$');

class AuthorizationRequired extends FirmwareProblem {
  const AuthorizationRequired(super.message);
}

class GitHubUnavailable extends FirmwareProblem {
  const GitHubUnavailable(super.message);
}

class GitHubIdentity {
  const GitHubIdentity(this.login, this.id, this.token);

  final String login;
  final int id;
  final String token;

  String get email => '$id+$login@users.noreply.github.com';
}

class GitHubAuth {
  const GitHubAuth(this.client, this.tokens);

  final http.Client client;
  final GitHubTokenStore tokens;

  Future<GitHubIdentity> verify(String input) async {
    final token = input.trim();
    if (token.isEmpty) throw const FirmwareProblem('请输入 GitHub Token。');
    if (!_patFormat.hasMatch(token)) {
      throw const FirmwareProblem(
        '请填写 GitHub 创建的 Fine-grained 或 Classic Token。',
      );
    }

    final user = await _get('/user', token);
    if (user case {
      'login': final String login,
      'id': final int id,
    } when login.isNotEmpty && id > 0) {
      const path = '/repos/$_repository';
      final repository = await _get(path, token);
      if (repository case {
        'full_name': final String name,
      } when name.toLowerCase() == _repository.toLowerCase()) {
        switch (repository) {
          case {'permissions': {'push': true}}:
            break;
          case {'permissions': {'push': false}}:
            throw const FirmwareProblem(
              '当前授权无法推送到 $_repository。请确认账号有 Write 或更高权限，并检查 Token 的仓库权限。',
            );
          default:
            throw const FirmwareProblem('GitHub 未返回仓库推送权限，无法验证当前授权。');
        }
      } else {
        throw const FirmwareProblem('GitHub 未返回预期的固件仓库。');
      }

      final branch = FirmwareBranch.test.name;
      final reference = await _get('$path/git/ref/heads/$branch', token);
      if (reference['ref'] != 'refs/heads/$branch') {
        throw const FirmwareProblem('GitHub 未返回预期的测试分支。');
      }
      return GitHubIdentity(login, id, token);
    }
    throw const FirmwareProblem('无法识别已授权的 GitHub 账号。');
  }

  Future<GitHubIdentity> verifyAndSave(String input) async {
    final identity = await verify(input);
    await tokens.save(identity.token);
    return identity;
  }

  Future<Map<String, Object?>> _get(String path, String token) async {
    final request = http.Request('GET', Uri.https('api.github.com', path))
      ..followRedirects = false
      ..headers['Accept'] = 'application/vnd.github+json'
      ..headers['Authorization'] = 'Bearer $token';
    try {
      final response = await client
          .send(request)
          .then(http.Response.fromStream)
          .timeout(const Duration(seconds: 20));
      final status = response.statusCode;
      if (status == 401) {
        throw const AuthorizationRequired('GitHub Token 无效、已过期或已撤销，请更换 Token。');
      }
      if (status == 429 ||
          (status == 403 &&
              (response.headers['x-ratelimit-remaining'] == '0' ||
                  response.headers.containsKey('retry-after')))) {
        throw const FirmwareProblem('GitHub 请求过于频繁，请稍后重试。');
      }
      if (status == 403 &&
          (response.headers['x-github-sso']?.startsWith('required') ?? false)) {
        throw const FirmwareProblem(
          '组织要求 SSO 授权。请在 GitHub 上为 Classic Token 配置 SSO 后重试。',
        );
      }
      if (path != '/user' && (status == 403 || status == 404)) {
        throw FirmwareProblem(
          '无法读取固件仓库或测试分支（HTTP $status）。请检查 Token 的仓库和 Contents 权限、'
          '组织审批或 SSO 设置，以及 test 分支是否存在。',
        );
      }
      if (status >= 500 && status < 600) {
        throw GitHubUnavailable('GitHub 服务暂不可用（HTTP $status），请稍后重试。');
      }
      if (status < 200 || status >= 300) {
        throw FirmwareProblem('GitHub 请求失败（HTTP $status）。');
      }
      final data = jsonDecode(utf8.decode(response.bodyBytes));
      if (data is Map<String, Object?>) return data;
      throw const FormatException();
    } on FormatException {
      throw const FirmwareProblem('无法识别 GitHub 的响应。');
    } on http.ClientException {
      throw const GitHubUnavailable('无法连接 GitHub，请检查网络后重试。');
    } on TimeoutException {
      throw const GitHubUnavailable('连接 GitHub 超时，请重试。');
    }
  }
}

class GitHubTokenStore {
  const GitHubTokenStore(this.storage);

  static const _key = 'firmware-tool-personal-access-token';
  final FlutterSecureStorage storage;

  Future<String?> read() async {
    final token = await storage.read(key: _key);
    if (token != null && !_patFormat.hasMatch(token)) {
      throw const AuthorizationRequired('本机保存的 GitHub Token 无效，请重新填写。');
    }
    return token;
  }

  Future<void> save(String token) => storage.write(key: _key, value: token);

  Future<void> clear() => storage.delete(key: _key);
}
