import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'firmware.dart';
import 'github.dart';

const updateDirectoryName = 'CYC-FirmwareTool-updates';
const _releasePath = '/repos/$repositoryOwner/$repositoryName/releases';
const _idleTimeout = Duration(seconds: 30);
final _versionPattern = RegExp(r'^(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)$');
final _digestPattern = RegExp(r'^sha256:([0-9a-f]{64})$');
final _nextPage = RegExp(r';\s*rel="next"(?:[,;]|$)');

enum UpdatePlatform {
  windowsX64('windows-x64-Setup.exe'),
  macosArm64('macos-arm64.dmg');

  const UpdatePlatform(this._suffix);

  final String _suffix;

  String filename(AppVersion version) => 'FirmwareTool-$version-$_suffix';
}

class AppVersion implements Comparable<AppVersion> {
  const AppVersion._(this.major, this.minor, this.patch);

  final int major;
  final int minor;
  final int patch;

  static AppVersion? parse(String value, {bool installed = false}) {
    final match = _versionPattern.firstMatch(
      installed ? value.split('+').first : value,
    );
    if (match == null) return null;
    final major = int.tryParse(match[1]!);
    final minor = int.tryParse(match[2]!);
    final patch = int.tryParse(match[3]!);
    if (major == null || minor == null || patch == null) return null;
    return AppVersion._(major, minor, patch);
  }

  @override
  int compareTo(AppVersion other) {
    final byMajor = major.compareTo(other.major);
    if (byMajor != 0) return byMajor;
    final byMinor = minor.compareTo(other.minor);
    return byMinor == 0 ? patch.compareTo(other.patch) : byMinor;
  }

  @override
  String toString() => '$major.$minor.$patch';
}

class UpdateRelease {
  const UpdateRelease._(
    this.version,
    this.notes,
    this.assetId,
    this.size,
    this.sha256Hex,
    this.filename,
  );

  final AppVersion version;
  final String notes;
  final int assetId;
  final int size;
  final String sha256Hex;

  final String filename;
  Uri get page => Uri.https(
    'github.com',
    '/$repositoryOwner/$repositoryName/releases/tag/tool-v$version',
  );
}

class DownloadedUpdate {
  const DownloadedUpdate._(this.release, this.file);

  final UpdateRelease release;
  final File file;
}

class InvalidUpdateInstaller extends FirmwareProblem {
  const InvalidUpdateInstaller([
    super.message = '安装包已不存在或校验失败。请重新下载，或在 GitHub 手动下载安装。',
  ]);
}

class UpdateCancelled implements Exception {
  const UpdateCancelled();
}

class UpdateCancellation {
  final _abort = Completer<void>();
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    _abortRequest();
  }

  void _abortRequest() {
    if (!_abort.isCompleted) _abort.complete();
  }

  void _check() {
    if (_cancelled) throw const UpdateCancelled();
  }
}

class GitHubUpdates {
  const GitHubUpdates(this.client, this.directory, {required this.platform});

  final http.Client client;
  final Directory directory;
  final UpdatePlatform platform;

  Future<void> discard(DownloadedUpdate update) =>
      update.file.parent.delete(recursive: true);

  Future<void> pruneOldDownloads(DateTime now) async {
    if (await FileSystemEntity.type(directory.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return;
    }
    final stageName = RegExp(r'^download-[A-Za-z0-9-]+$');
    final expires = now.subtract(const Duration(days: 7));
    await for (final entity in directory.list(followLinks: false)) {
      if (entity is Directory &&
          stageName.hasMatch(p.basename(entity.path)) &&
          (await entity.stat()).modified.isBefore(expires)) {
        await entity.delete(recursive: true);
      }
    }
  }

  Future<({bool published, UpdateRelease? update})> check(
    String token,
    AppVersion current,
  ) async {
    AppVersion? latest;
    Map<String, Object?>? release;
    for (var page = 1; ; page++) {
      final control = UpdateCancellation();
      final request = _request(
        Uri.https('api.github.com', _releasePath, {
          'per_page': '100',
          'page': '$page',
        }),
        token: token,
        control: control,
      );
      final response = await _network(control, () async {
        final response = await client.send(request).timeout(_idleTimeout);
        _requireStatus(response);
        return http.Response.fromStream(response).timeout(_idleTimeout);
      });
      final Object? data;
      try {
        data = jsonDecode(utf8.decode(response.bodyBytes));
      } on FormatException {
        throw const FirmwareProblem('无法识别 GitHub 的更新响应。');
      }
      if (data is! List) {
        throw const FirmwareProblem('无法识别 GitHub 的更新响应。');
      }
      for (final item in data) {
        if (item
            case {
              'tag_name': final String tag,
              'draft': false,
              'prerelease': false,
            }
            when tag.startsWith('tool-v')) {
          final version = AppVersion.parse(tag.substring(6));
          if (version != null &&
              (latest == null || version.compareTo(latest) > 0) &&
              item is Map<String, Object?>) {
            latest = version;
            release = item;
          }
        }
      }
      if (!_nextPage.hasMatch(response.headers['link'] ?? '')) break;
    }

    final version = latest;
    if (version == null) return (published: false, update: null);
    if (version.compareTo(current) <= 0) return (published: true, update: null);
    final filename = platform.filename(version);
    final assets = release!['assets'];
    if (assets is List) {
      final matches = assets.where(
        (asset) => asset is Map && asset['name'] == filename,
      );
      if (matches.length == 1) {
        if (matches.single
            case {
              'id': final int id,
              'state': 'uploaded',
              'size': final int size,
              'digest': final String digest,
            }
            when id > 0 && size > 0 && size < 2 * 1024 * 1024 * 1024) {
          final sha256Hex = _digestPattern.firstMatch(digest)?[1];
          if (sha256Hex != null) {
            final notes = release['body'];
            return (
              published: true,
              update: UpdateRelease._(
                version,
                notes is String ? notes.trim() : '',
                id,
                size,
                sha256Hex,
                filename,
              ),
            );
          }
        }
      }
    }
    throw FirmwareProblem('新版 $version 的安装包缺失或校验信息无效，请联系发布者。');
  }

  Future<DownloadedUpdate> download(
    String token,
    UpdateRelease release, {
    required UpdateCancellation cancellation,
    required void Function(int received) onProgress,
  }) async {
    cancellation._check();
    if (await FileSystemEntity.type(directory.path, followLinks: false) ==
        FileSystemEntityType.link) {
      throw const FirmwareProblem('更新暂存目录无效。');
    }
    await directory.create(recursive: true);
    final stage = await directory.createTemp('download-');
    var succeeded = false;
    try {
      final partial = File(p.join(stage.path, 'installer.part'));
      final request = _request(
        Uri.https('api.github.com', '$_releasePath/assets/${release.assetId}'),
        token: token,
        binary: true,
        control: cancellation,
      );
      await _network(cancellation, () async {
        var response = await client.send(request).timeout(_idleTimeout);
        if (response.statusCode == 302) {
          final location = Uri.tryParse(response.headers['location'] ?? '');
          if (location == null ||
              location.scheme != 'https' ||
              location.userInfo.isNotEmpty ||
              location.port != 443 ||
              (location.host != 'release-assets.githubusercontent.com' &&
                  location.host != 'objects.githubusercontent.com')) {
            throw const FirmwareProblem('GitHub 返回了不受信任的下载地址。');
          }
          await response.stream.drain<void>().timeout(_idleTimeout);
          cancellation._check();
          response = await client
              .send(_request(location, binary: true, control: cancellation))
              .timeout(_idleTimeout);
        }
        _requireStatus(response);
        if (response.contentLength case final length?
            when length != release.size) {
          throw const FirmwareProblem('安装包大小与发布信息不符。');
        }
        var received = 0;
        final file = await partial.open(mode: FileMode.writeOnly);
        try {
          await for (final bytes in response.stream.timeout(_idleTimeout)) {
            cancellation._check();
            received += bytes.length;
            if (received > release.size) {
              throw const FirmwareProblem('安装包大小与发布信息不符。');
            }
            await file.writeFrom(bytes);
            onProgress(received);
          }
        } finally {
          await file.close();
        }
        if (received != release.size) {
          throw const FirmwareProblem('安装包下载不完整，请重试。');
        }
      });

      cancellation._check();
      final actual = await sha256.bind(partial.openRead()).first;
      cancellation._check();
      if (actual.toString() != release.sha256Hex) {
        throw const FirmwareProblem('安装包 SHA-256 校验失败，请重新下载。');
      }
      final file = await partial.rename(p.join(stage.path, release.filename));
      cancellation._check();
      succeeded = true;
      return DownloadedUpdate._(release, file);
    } finally {
      if (!succeeded) await stage.delete(recursive: true);
    }
  }

  http.AbortableRequest _request(
    Uri uri, {
    String? token,
    bool binary = false,
    required UpdateCancellation control,
  }) => http.AbortableRequest('GET', uri, abortTrigger: control._abort.future)
    ..followRedirects = false
    ..headers['Accept'] = binary
        ? 'application/octet-stream'
        : 'application/vnd.github+json'
    ..headers['X-GitHub-Api-Version'] = '2022-11-28'
    ..headers.addAll({if (token != null) 'Authorization': 'Bearer $token'});

  Future<T> _network<T>(
    UpdateCancellation cancellation,
    Future<T> Function() action,
  ) async {
    cancellation._check();
    try {
      return await action();
    } on TimeoutException {
      cancellation._check();
      throw const FirmwareProblem('连接 GitHub 超时，请重试。');
    } on http.ClientException {
      cancellation._check();
      throw const FirmwareProblem('无法连接 GitHub，请检查网络后重试。');
    } finally {
      cancellation._abortRequest();
    }
  }

  void _requireStatus(http.StreamedResponse response) {
    final status = response.statusCode;
    if (status == 200) return;
    if (status == 401) {
      throw const FirmwareProblem('GitHub Token 无效或已过期，请在「Token 管理」重新授权。');
    }
    if (status == 429 ||
        (status == 403 &&
            (response.headers['x-ratelimit-remaining'] == '0' ||
                response.headers.containsKey('retry-after')))) {
      throw const FirmwareProblem('GitHub 请求过于频繁，请稍后重试。');
    }
    if (status == 403 || status == 404) {
      throw const FirmwareProblem('无法访问更新或安装包，请检查 GitHub 仓库权限、组织 SSO 或联系发布者。');
    }
    throw FirmwareProblem('GitHub 更新请求失败（HTTP $status）。');
  }
}
