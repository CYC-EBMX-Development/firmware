import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'firmware.dart';
import 'github.dart';

enum WorkspaceStatus { current, pendingPush, diverged }

class WorkspaceSnapshot {
  const WorkspaceSnapshot({
    required this.branch,
    required this.revision,
    required this.publishedRevision,
    required this.manifest,
    required this.binaries,
    required this.status,
    required this.changes,
  });

  final FirmwareBranch branch;
  final String revision;
  final String publishedRevision;
  final FirmwareManifest manifest;
  final List<FirmwareBinary> binaries;
  final WorkspaceStatus status;
  final Map<EntryKey, FirmwareChange> changes;

  FirmwareChange? get pendingPush => changes.values
      .where((change) => change.pendingCommit != null)
      .firstOrNull;
}

class ReviewRequired extends FirmwareProblem {
  const ReviewRequired([super.message = '分支或此条目的改动已更新。请重新检查后继续。']);
}

typedef _TreeEntry = ({String mode, String objectId, String name});

class FirmwareWorkspace {
  FirmwareWorkspace(
    this.root,
    this.branch, {
    this.identity,
    String remote = repositoryUrl,
  }) : _remote = remote {
    if (identity != null && remote != repositoryUrl) {
      throw ArgumentError(
        'Credentials may only be used with the firmware repository.',
      );
    }
  }

  final Directory root;
  final FirmwareBranch branch;
  final GitHubIdentity? identity;
  final String _remote;
  String get _directory => p.join(root.path, branch.name);
  String get _branchRef => 'refs/heads/${branch.name}';
  String get _upstream => 'refs/remotes/origin/${branch.name}';
  File get _legacyFile => File(p.join(root.path, '${branch.name}-draft.json'));
  File get _changesFile =>
      File(p.join(root.path, '${branch.name}-changes.json'));
  File _binaryFile(String id) =>
      File(p.join(root.path, '${branch.name}-binaries', id));

  static Future<void> checkGit() async {
    try {
      final result = await Process.run('git', ['--version']);
      final version = RegExp(
        r'^git version (\d+)\.(\d+)',
      ).firstMatch(result.stdout as String);
      if (result.exitCode == 0 && version != null) {
        final major = int.parse(version[1]!);
        final minor = int.parse(version[2]!);
        if (major > 2 || (major == 2 && minor >= 31)) return;
        throw const FirmwareProblem('Git 版本过旧，请升级到 Git 2.31 或更新版本。');
      }
    } on ProcessException {
      // The desktop process may have a different PATH from the user's shell.
    }
    throw const FirmwareProblem('找不到可用的 Git。请安装 Git 并将其加入系统 PATH，然后重试。');
  }

  Map<String, String> _environment({
    required bool network,
    String? index,
    bool author = false,
  }) {
    final authorization = network ? identity : null;
    final config = {
      'core.autocrlf': 'false',
      'core.fsmonitor': 'false',
      'core.hooksPath': '.git/firmware-tool-disabled-hooks',
      'credential.helper': '',
      'http.followRedirects': 'false',
      'http.sslVerify': 'true',
      'http.lowSpeedLimit': '1',
      'http.lowSpeedTime': '60',
      if (authorization != null)
        'http.$repositoryUrl.extraHeader':
            'Authorization: Basic ${_basic(authorization)}',
    }.entries.toList();
    return {
      for (final entry in Platform.environment.entries)
        if (!entry.key.toUpperCase().startsWith('GIT_')) entry.key: entry.value,
      'GIT_TERMINAL_PROMPT': '0',
      'GIT_CONFIG_NOSYSTEM': '1',
      'GIT_CONFIG_GLOBAL': Platform.isWindows ? 'NUL' : '/dev/null',
      'GIT_CONFIG_COUNT': '${config.length}',
      for (var i = 0; i < config.length; i++) ...{
        'GIT_CONFIG_KEY_$i': config[i].key,
        'GIT_CONFIG_VALUE_$i': config[i].value,
      },
      if (index != null) 'GIT_INDEX_FILE': index,
      if (author) ...{
        'GIT_AUTHOR_NAME': identity?.login ?? 'firmware-tool',
        'GIT_AUTHOR_EMAIL': identity?.email ?? 'firmware-tool@example.invalid',
        'GIT_COMMITTER_NAME': identity?.login ?? 'firmware-tool',
        'GIT_COMMITTER_EMAIL':
            identity?.email ?? 'firmware-tool@example.invalid',
      },
    };
  }

  String _basic(GitHubIdentity identity) =>
      base64Encode(utf8.encode('${identity.login}:${identity.token}'));

  Future<Uint8List> _git(
    List<String> args, {
    String? workingDirectory,
    String? index,
    List<int>? input,
    bool network = false,
    bool author = false,
  }) async {
    try {
      final process = await Process.start(
        'git',
        args,
        workingDirectory: workingDirectory ?? _directory,
        environment: _environment(
          network: network,
          index: index,
          author: author,
        ),
        includeParentEnvironment: false,
      );
      final output = process.stdout
          .fold(BytesBuilder(copy: false), (bytes, data) => bytes..add(data))
          .then((bytes) => bytes.takeBytes());
      final errors = process.stderr
          .transform(const Utf8Decoder(allowMalformed: true))
          .join();
      final stdin = () async {
        try {
          if (input != null) process.stdin.add(input);
          await process.stdin.close();
          return true;
        } on IOException {
          return false;
        }
      }();
      final (
        bytes,
        stderr,
        status,
        inputWritten,
      ) = await (output, errors, process.exitCode, stdin).wait.timeout(
        const Duration(minutes: 5),
        onTimeout: () {
          process.kill();
          throw FirmwareProblem('Git ${args.first} 超时，请检查连接和本地工作区。');
        },
      );
      if (status != 0) {
        var details = stderr.trim();
        if (network && args.first == 'push') {
          final remoteStatus = utf8.decode(bytes, allowMalformed: true).trim();
          if (remoteStatus.isNotEmpty) {
            details = '$details\n$remoteStatus'.trim();
          }
        }
        final account = identity;
        if (account != null) {
          details = details
              .replaceAll(account.token, '[REDACTED]')
              .replaceAll(_basic(account), '[REDACTED]');
        }
        if (network &&
            RegExp(
              r'\b401\b|invalid username or token|authentication failed',
              caseSensitive: false,
            ).hasMatch(details)) {
          throw const AuthorizationRequired('GitHub 授权已失效，请更换 Token。');
        }
        throw FirmwareProblem(
          'Git ${args.first} 失败（$status）${details.isEmpty ? '' : '：\n$details'}',
        );
      }
      if (!inputWritten) throw FirmwareProblem('无法向 Git ${args.first} 写入数据。');
      return bytes;
    } on ProcessException {
      throw const FirmwareProblem('无法启动 Git。请检查 Git 是否仍在系统 PATH 中，工作区是否可访问。');
    }
  }

  Future<String> _text(
    List<String> args, {
    String? index,
    List<int>? input,
    bool author = false,
  }) async => utf8
      .decode(await _git(args, index: index, input: input, author: author))
      .trim();

  Future<T> _locked<T>(Future<T> Function() action) async {
    await root.create(recursive: true);
    final lock = await File(
      p.join(root.path, '${branch.name}.lock'),
    ).open(mode: FileMode.append);
    try {
      try {
        await lock.lock(FileLock.exclusive);
      } on FileSystemException {
        throw const FirmwareProblem('该分支工作区正在被另一个工具窗口使用。');
      }
      return await action();
    } finally {
      await lock.close();
    }
  }

  Future<void> _ensureClone() async {
    if (await Directory(_directory).exists()) {
      await _verifyClone();
      return;
    }
    final temp = await root.createTemp('cloning-');
    try {
      final checkout = p.join(temp.path, 'checkout');
      await _git(
        [
          'clone',
          '--no-tags',
          '--no-local',
          '--single-branch',
          '--template=',
          '--branch',
          branch.name,
          '--',
          _remote,
          checkout,
        ],
        workingDirectory: root.path,
        network: true,
      );
      await Directory(checkout).rename(_directory);
    } finally {
      await temp.delete(recursive: true);
    }
    await _verifyClone();
  }

  Future<void> _verifyClone() async {
    final directoryType = await FileSystemEntity.type(
      _directory,
      followLinks: false,
    );
    final gitType = await FileSystemEntity.type(
      p.join(_directory, '.git'),
      followLinks: false,
    );
    if (directoryType != FileSystemEntityType.directory ||
        gitType != FileSystemEntityType.directory ||
        await _text(['symbolic-ref', 'HEAD']) != _branchRef ||
        await _text(['remote', 'get-url', 'origin']) != _remote) {
      throw FirmwareProblem('不是预期的 ${branch.name} 固件工作区，已停止操作。');
    }
    if ((await _text([
      'status',
      '--porcelain=v1',
      '--untracked-files=all',
    ])).isNotEmpty) {
      throw FirmwareProblem('本地 ${branch.name} 工作区有工具之外的改动。请保留这些文件并清理工作区后重试。');
    }
  }

  Future<Map<EntryKey, FirmwareChange>> _readChanges() async {
    final changes = <EntryKey, FirmwareChange>{};
    try {
      if (await _changesFile.exists()) {
        final value = jsonDecode(await _changesFile.readAsString());
        if (value is! List<Object?>) throw const FormatException();
        for (final record in value) {
          final change = FirmwareChangeRecord.fromJson(record);
          if (changes.containsKey(change.target)) throw const FormatException();
          changes[change.target] = change;
        }
      }
      if (await _legacyFile.exists()) {
        final old = jsonDecode(await _legacyFile.readAsString());
        if (old case {'binary': final String encoded}) {
          final bytes = base64Decode(encoded);
          _validateBinary(bytes);
          final id = pendingBinaryId(bytes);
          final change = FirmwareChangeRecord.fromJson({
            ...old,
            'binaryId': id,
          });
          if (!changes.containsKey(change.target)) {
            await _storeBinary(id, bytes);
            changes[change.target] = change;
            await _writeChanges(changes);
          } else if (changes[change.target] != change) {
            throw const FormatException();
          }
          await _legacyFile.delete();
        } else {
          throw const FormatException();
        }
      }
      if (changes.values
              .where((change) => change.pendingCommit != null)
              .length >
          1) {
        throw const FormatException();
      }
      return changes;
    } on FormatException {
      throw const FirmwareProblem('本地未发布记录损坏，已停止操作。');
    } on ArgumentError {
      throw const FirmwareProblem('本地未发布记录格式不受支持，已停止操作。');
    }
  }

  Future<void> _replaceFile(File target, List<int> bytes) =>
      _writeStaged(target, (file) => file.writeAsBytes(bytes, flush: true));

  Future<void> _writeStaged(
    File target,
    Future<void> Function(File) write,
  ) async {
    final temp = await target.parent.createTemp('writing-');
    try {
      final file = File(p.join(temp.path, 'data'));
      await write(file);
      await file.rename(target.path);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<void> _writeChanges(Map<EntryKey, FirmwareChange> changes) =>
      _replaceFile(
        _changesFile,
        utf8.encode(
          jsonEncode([for (final change in changes.values) change.toJson()]),
        ),
      );

  Future<void> _storeBinary(String id, List<int> bytes) async {
    final file = _binaryFile(id);
    await file.parent.create(recursive: true);
    if (await file.exists() && await file.length() == bytes.length) {
      final cached = await sha256.bind(file.openRead()).first;
      if (cached.toString() == id) return;
    }
    await _replaceFile(file, bytes);
  }

  Future<void> _updateChange(
    Map<EntryKey, FirmwareChange> changes,
    EntryKey target,
    FirmwareChange? next,
  ) async {
    final previous = changes[target];
    if (next == null) {
      changes.remove(target);
    } else {
      changes[target] = next;
    }
    await _writeChanges(changes);
    if (previous?.binaryId case final id?
        when !changes.values.any((change) => change.binaryId == id)) {
      final file = _binaryFile(id);
      if (await file.exists()) await file.delete();
    }
  }

  void _validateBinary(List<int> binary) {
    if (binary.isEmpty || binary.length > maxBinaryBytes) {
      throw const FirmwareProblem('固件必须为非空 .bin 文件，且不能超过 100 MiB。');
    }
  }

  Future<String> _head() => _text(['rev-parse', 'HEAD']);

  Future<List<int>> _blob(String revision, String file, {String? index}) =>
      _git(['cat-file', 'blob', '$revision:$file'], index: index);

  Future<FirmwareManifest> _manifest(String revision) async =>
      FirmwareManifest.read(
        await _blob(revision, manifestPath),
        await _blob(revision, checksumPath),
      );

  Future<List<_TreeEntry>> _firmwareTree(String revision) async {
    try {
      final output = utf8.decode(
        await _git(['ls-tree', '-z', '$revision:cyc']),
      );
      return [
        for (final entry in output.split('\u0000'))
          if (entry.isNotEmpty) _parseTreeEntry(entry),
      ];
    } on FormatException {
      throw const FirmwareProblem('无法读取 Git 固件目录中的文件名或对象。');
    }
  }

  _TreeEntry _parseTreeEntry(String entry) {
    final tab = entry.indexOf('\t');
    if (tab < 0) throw const FormatException();
    final fields = entry.substring(0, tab).split(' ');
    if (fields.length != 3) throw const FormatException();
    return (
      mode: fields[0],
      objectId: fields[2],
      name: entry.substring(tab + 1),
    );
  }

  Future<List<FirmwareBinary>> _binaries(
    String revision,
    FirmwareManifest manifest,
    Iterable<FirmwareChange> changes,
  ) async {
    final tree = await _firmwareTree(revision);
    final names = <String, int>{};
    final links = <String>{};
    for (final file in tree) {
      final name = file.name.toLowerCase();
      names.update(name, (count) => count + 1, ifAbsent: () => 1);
      if (file.mode == '120000') links.add(name);
    }
    final references = <String, List<EntryKey>>{};
    final foldedReferences = <String>{};
    var unresolved = false;
    for (final device in manifest.devices.entries) {
      for (final variant in device.value.entries) {
        final url = variant.value.filename;
        final name = url.toLowerCase();
        if (!_isDirectBinaryReference(url) || links.contains(name)) {
          unresolved = true;
        }
        (references[url] ??= []).add((
          device: device.key,
          variant: variant.key,
        ));
        foldedReferences.add(name);
      }
    }
    final drafts = {
      for (final change in changes)
        if (change.filename case final filename?) filename.toLowerCase(),
    };
    final files =
        [
          for (final file in tree)
            if (_isRegularFile(file) &&
                file.name.toLowerCase().endsWith('.bin'))
              FirmwareBinary(
                filename: file.name,
                objectId: file.objectId,
                references: List.unmodifiable(references[file.name] ?? []),
                reservedByDraft: drafts.contains(file.name.toLowerCase()),
                ambiguousReference:
                    unresolved ||
                    names[file.name.toLowerCase()]! > 1 ||
                    foldedReferences.contains(file.name.toLowerCase()),
              ),
        ]..sort(
          (a, b) =>
              a.filename.toLowerCase().compareTo(b.filename.toLowerCase()),
        );
    return List.unmodifiable(files);
  }

  bool _isRegularFile(_TreeEntry entry) =>
      entry.mode == '100644' || entry.mode == '100755';

  bool _isDirectBinaryReference(String url) =>
      url.toLowerCase().endsWith('.bin') &&
      url.trim() == url &&
      !RegExp(r'[/\\%?#:\x00-\x1f]').hasMatch(url);

  Future<void> _fetch() async {
    await _git([
      'fetch',
      '--no-tags',
      '--no-recurse-submodules',
      '--',
      _remote,
      '+$_branchRef:$_upstream',
    ], network: true);
  }

  Future<void> _advance(String revision) async {
    await _git([
      'merge',
      '--ff-only',
      '--no-overwrite-ignore',
      '--no-edit',
      revision,
    ]);
  }

  Future<WorkspaceSnapshot> _snapshot(
    String revision,
    WorkspaceStatus status,
    Map<EntryKey, FirmwareChange> changes,
  ) async {
    final publishedRevision = status == WorkspaceStatus.current
        ? revision
        : await _text(['rev-parse', '$revision^']);
    final manifest = await _manifest(publishedRevision);
    return WorkspaceSnapshot(
      branch: branch,
      revision: revision,
      publishedRevision: publishedRevision,
      manifest: manifest,
      binaries: await _binaries(publishedRevision, manifest, changes.values),
      status: status,
      changes: Map.unmodifiable(changes),
    );
  }

  Future<WorkspaceStatus> _relationship(String head, String remote) async {
    final counts = (await _text([
      'rev-list',
      '--left-right',
      '--count',
      '$head...$remote',
    ])).split(RegExp(r'\s+'));
    if (counts[0] == '0') return WorkspaceStatus.current;
    return counts[1] == '0'
        ? WorkspaceStatus.pendingPush
        : WorkspaceStatus.diverged;
  }

  Future<WorkspaceStatus> _reviewedDeletionStatus(
    WorkspaceStatus status,
    String head,
    String remote,
    FirmwareChange? pending,
  ) async {
    if (status == WorkspaceStatus.pendingPush &&
        pending?.kind.deletes == true &&
        remote != await _text(['rev-parse', '$head^'])) {
      return WorkspaceStatus.diverged;
    }
    return status;
  }

  Future<WorkspaceSnapshot> _sync() async {
    await _ensureClone();
    await _fetch();
    final head = await _head();
    final remote = await _text(['rev-parse', _upstream]);
    final changes = await _readChanges();
    final pending = changes.values
        .where((change) => change.pendingCommit != null)
        .firstOrNull;
    final relationship = await _relationship(head, remote);
    final status = await _reviewedDeletionStatus(
      relationship,
      head,
      remote,
      pending,
    );
    if (status != WorkspaceStatus.current) {
      if (pending?.pendingCommit != head) {
        throw const FirmwareProblem('本地存在无法确认来源的提交，已停止同步和发布。');
      }
      return _snapshot(head, status, changes);
    }
    if (head != remote) {
      await _manifest(remote);
      await _advance(remote);
    }
    if (pending != null) {
      await _updateChange(
        changes,
        pending.target,
        head == pending.pendingCommit ? null : pending.revise(),
      );
    }
    return _snapshot(remote, WorkspaceStatus.current, changes);
  }

  Future<WorkspaceSnapshot> sync() => _locked(_sync);

  Future<({WorkspaceSnapshot snapshot, String? problem})>
  syncWithFallback() async {
    try {
      return (snapshot: await sync(), problem: null);
    } on AuthorizationRequired {
      rethrow;
    } on FirmwareProblem catch (error) {
      final snapshot = await cachedAfter(error);
      if (snapshot == null) rethrow;
      return (snapshot: snapshot, problem: error.message);
    }
  }

  Future<WorkspaceSnapshot?> cachedAfter(FirmwareProblem original) async {
    try {
      return await cached();
    } on FirmwareProblem catch (cached) {
      throw FirmwareProblem('${original.message}\n无法加载本地快照：${cached.message}');
    } on FileSystemException catch (cached) {
      throw FirmwareProblem('${original.message}\n无法加载本地快照：${cached.message}');
    }
  }

  Future<WorkspaceSnapshot?> cached() => _locked(() async {
    if (!await Directory(_directory).exists()) return null;
    await _verifyClone();
    final head = await _head();
    final remote = await _text(['rev-parse', _upstream]);
    final changes = await _readChanges();
    final status = await _reviewedDeletionStatus(
      await _relationship(head, remote),
      head,
      remote,
      changes.values
          .where((change) => change.pendingCommit == head)
          .firstOrNull,
    );
    if (status != WorkspaceStatus.current &&
        !changes.values.any((change) => change.pendingCommit == head)) {
      throw const FirmwareProblem('本地存在无法确认来源的提交，无法显示工作区。');
    }
    return _snapshot(head, status, changes);
  });

  Future<void> downloadBinary(
    WorkspaceSnapshot reviewed,
    FirmwareBinary binary,
    File destination,
  ) => _locked(() async {
    _reviewedPaths(reviewed, [binary]);
    await _verifyClone();
    await _replaceFile(
      await _downloadTarget(destination),
      await _blob(reviewed.publishedRevision, 'cyc/${binary.filename}'),
    );
  });

  Future<File> _downloadTarget(File destination) async {
    final path = p.normalize(destination.absolute.path);
    final parent = await Directory(p.dirname(path)).resolveSymbolicLinks();
    final workspaceRoot = await root.resolveSymbolicLinks();
    final resolved = p.join(parent, p.basename(path));
    String comparable(String value) =>
        Platform.isWindows || Platform.isMacOS ? value.toLowerCase() : value;
    if (p.equals(comparable(workspaceRoot), comparable(resolved)) ||
        p.isWithin(comparable(workspaceRoot), comparable(resolved))) {
      throw const FirmwareProblem('不能将固件下载到应用工作区。请选择其他保存位置。');
    }
    return File(resolved);
  }

  Future<void> downloadZip(
    WorkspaceSnapshot reviewed,
    List<FirmwareBinary> binaries,
    File destination,
  ) => _locked(() async {
    final paths = _reviewedPaths(reviewed, binaries);
    final byName = <String, String>{};
    for (final binary in binaries) {
      final name = binary.filename;
      if (name.length > 255 ||
          RegExp(r'[<>:"/\\|?*\x00-\x1f]').hasMatch(name) ||
          RegExp(
            r'^(CON|PRN|AUX|NUL|COM[1-9¹²³]|LPT[1-9¹²³]) *\.',
            caseSensitive: false,
          ).hasMatch(name)) {
        throw FirmwareProblem('无法导出 ZIP：文件名「$name」与 Windows 解压不兼容。');
      }
      final previous = byName.putIfAbsent(name.toLowerCase(), () => name);
      if (previous != name) {
        throw FirmwareProblem('无法导出 ZIP：「$previous」和「$name」解压时会发生文件名冲突。');
      }
    }
    await _verifyClone();
    await _writeStaged(await _downloadTarget(destination), (file) async {
      final output = OutputFileStream(file.path);
      final zip = ZipEncoder();
      try {
        zip.startEncode(output);
        for (final path in paths) {
          final bytes = await _blob(reviewed.publishedRevision, path);
          zip.add(ArchiveFile.bytes(p.basename(path), bytes)
            ..compression = CompressionType.none);
        }
        zip.endEncode();
      } finally {
        await output.close();
      }
    });
  });

  Set<String> _reviewedPaths(
    WorkspaceSnapshot reviewed,
    List<FirmwareBinary> binaries,
  ) {
    final available = reviewed.binaries.toSet();
    final paths = {for (final binary in binaries) 'cyc/${binary.filename}'};
    if (reviewed.branch != branch ||
        paths.isEmpty ||
        paths.length != binaries.length ||
        !binaries.every(available.contains)) {
      throw const ReviewRequired('所选固件无效，请重新选择。');
    }
    return paths;
  }

  Future<WorkspaceSnapshot> deleteBinary(
    WorkspaceSnapshot reviewed,
    FirmwareBinary binary,
  ) => deleteBinaries(reviewed, [binary]);

  Future<WorkspaceSnapshot> deleteBinaries(
    WorkspaceSnapshot reviewed,
    List<FirmwareBinary> binaries,
  ) => _locked(() async {
    const changed = ReviewRequired('分支已更新，请检查后重新确认删除。');
    final paths = _reviewedPaths(reviewed, binaries);
    if (reviewed.status != WorkspaceStatus.current ||
        reviewed.pendingPush != null) {
      throw changed;
    }
    final snapshot = await _sync();
    if (snapshot.status != WorkspaceStatus.current ||
        snapshot.pendingPush != null ||
        snapshot.revision != reviewed.revision) {
      throw changed;
    }
    final current = {for (final file in snapshot.binaries) file.filename: file};
    for (final binary in binaries) {
      final file = current[binary.filename];
      if (file == null || file.objectId != binary.objectId) throw changed;
      if (file.deletionBlock case final problem?) {
        throw FirmwareProblem('${file.filename}：$problem');
      }
    }

    final revision = snapshot.revision;
    final temp = await root.createTemp('index-');
    final index = p.join(temp.path, 'index');
    final String commit;
    try {
      await _git(['read-tree', revision], index: index);
      await _removeIndexPaths(index, paths);
      await _verifyIndexPaths(index, revision, {}, paths);
      commit = await _commitTree(
        index,
        revision,
        binaries.length == 1
            ? 'chore(firmware): 删除 ${jsonEncode(binaries.single.filename)}'
            : 'chore(firmware): 批量删除 ${binaries.length} 个固件',
      );
    } finally {
      await temp.delete(recursive: true);
    }
    try {
      await _pushRevision(commit, expectedParent: revision);
    } on AuthorizationRequired {
      rethrow;
    } on FirmwareProblem catch (error) {
      throw FirmwareProblem('未确认远端已删除固件。请先同步分支，再检查文件是否仍存在。\n${error.message}');
    }
    try {
      await _advance(commit);
      await _git(['update-ref', _upstream, commit]);
      return await _snapshot(commit, WorkspaceStatus.current, snapshot.changes);
    } on FirmwareProblem catch (error) {
      throw FirmwareProblem('远端已接受删除，但未能刷新本地快照。请同步分支。\n${error.message}');
    }
  });

  Future<void> _removeIndexPaths(String index, Set<String> paths) async {
    if (paths.isEmpty) return;
    await _git(
      ['update-index', '--force-remove', '-z', '--stdin'],
      index: index,
      input: utf8.encode('${paths.join('\u0000')}\u0000'),
    );
  }

  Future<void> _verifyIndexPaths(
    String index,
    String revision,
    Set<String> writes,
    Set<String> removals,
  ) async {
    final diff = await _git([
      'diff-index',
      '--cached',
      '--name-status',
      '--no-renames',
      '-z',
      revision,
      '--',
    ], index: index);
    final records = utf8.decode(diff).split('\u0000');
    if (records.length != (writes.length + removals.length) * 2 + 1 ||
        records.last.isNotEmpty) {
      throw const FirmwareProblem('提交包含非预期的文件变动，已停止操作。');
    }
    final seen = <String>{};
    for (var i = 0; i < records.length - 1; i += 2) {
      final status = records[i];
      final path = records[i + 1];
      if (!seen.add(path) ||
          !(status == 'D'
              ? removals.contains(path)
              : (status == 'A' || status == 'M') && writes.contains(path))) {
        throw const FirmwareProblem('提交包含非预期的文件变动，已停止操作。');
      }
    }
  }

  Future<WorkspaceSnapshot> saveFirmware({
    required EntryKey target,
    required EditKind kind,
    required String version,
    required String filename,
    required Uint8List binary,
    required String baseRevision,
    required FirmwareChange? expected,
  }) => saveVariant(
    target: target,
    kind: kind,
    name: expected?.newName ?? target.variant!,
    version: version,
    replacement: (filename: filename, bytes: binary),
    baseRevision: baseRevision,
    expected: expected,
  );

  Future<WorkspaceSnapshot> saveDate({
    required EntryKey target,
    required String version,
    required String baseRevision,
    required FirmwareChange? expected,
  }) => saveVariant(
    target: target,
    kind: expected?.kind ?? EditKind.update,
    name: expected?.newName ?? target.variant!,
    version: version,
    baseRevision: baseRevision,
    expected: expected,
  );

  Future<WorkspaceSnapshot> saveVariant({
    required EntryKey target,
    required EditKind kind,
    required String name,
    required String version,
    required String baseRevision,
    required FirmwareChange? expected,
    ({String filename, Uint8List bytes})? replacement,
  }) => _edit(target, expected, (manifest, changes) async {
    if (kind.structural || expected?.kind.structural == true) {
      throw const FirmwareProblem('请先撤销删除草稿，再编辑变体。');
    }
    final newName = name.trim() == target.variant ? null : name.trim();
    if (replacement == null &&
        version == (expected?.version ?? manifest.entry(target)?.version) &&
        newName == expected?.newName) {
      return expected;
    }
    if (replacement != null) {
      validateBinaryName(replacement.filename);
      _validateBinary(replacement.bytes);
    }
    final id = replacement == null
        ? expected?.binaryId
        : pendingBinaryId(replacement.bytes);
    if (id == null &&
        newName == null &&
        manifest.entry(target)?.version == version) {
      return null;
    }
    final FirmwareChange change = (
      kind: kind,
      target: target,
      filename: replacement?.filename ?? expected?.filename,
      binaryId: id,
      version: version,
      baseRevision: baseRevision,
      pendingCommit: null,
      newName: newName,
      cleanFirmware: false,
    );
    _validateDraft(manifest, changes, change);
    if (replacement != null) await _storeBinary(id!, replacement.bytes);
    return change;
  }, baseRevision: baseRevision);

  Future<WorkspaceSnapshot> saveStructure({
    required EntryKey target,
    required EditKind kind,
    required String baseRevision,
    String? newName,
    bool cleanFirmware = false,
  }) => _edit(target, null, (manifest, changes) async {
    if (!kind.structural ||
        (kind == EditKind.renameDevice) != (newName != null) ||
        (cleanFirmware && !kind.deletes)) {
      throw const FirmwareProblem('设备或变体操作无效。');
    }
    if (kind == EditKind.renameDevice && newName!.trim() == target.device) {
      return null;
    }
    final FirmwareChange change = (
      kind: kind,
      target: target,
      filename: null,
      binaryId: null,
      version: '',
      baseRevision: baseRevision,
      pendingCommit: null,
      newName: newName?.trim(),
      cleanFirmware: cleanFirmware,
    );
    _validateDraft(manifest, changes, change);
    return change;
  }, baseRevision: baseRevision);

  void _validateDraft(
    FirmwareManifest manifest,
    Map<EntryKey, FirmwareChange> changes,
    FirmwareChange change,
  ) {
    manifest.validateChange(branch: branch, change: change);
    if (changes.values.any(
      (other) => other.target != change.target && change.conflictsWith(other),
    )) {
      throw const FirmwareProblem('此操作与未发布的草稿冲突，请先上传或撤销相关草稿。');
    }
  }

  Future<WorkspaceSnapshot> discardChange(FirmwareChange expected) =>
      _edit(expected.target, expected, (_, _) async => null);

  Future<WorkspaceSnapshot> _edit(
    EntryKey target,
    FirmwareChange? expected,
    Future<FirmwareChange?> Function(
      FirmwareManifest,
      Map<EntryKey, FirmwareChange>,
    )
    build, {
    String? baseRevision,
  }) => _locked(() async {
    await _verifyClone();
    final changes = await _readChanges();
    if (changes.values.any((change) => change.pendingCommit != null)) {
      throw const FirmwareProblem('请先处理已有的待推送提交。');
    }
    if (changes[target] != expected) throw const ReviewRequired();
    final revision = await _head();
    if (baseRevision != null && revision != baseRevision) {
      throw const ReviewRequired();
    }
    final manifest = await _manifest(revision);
    final next = await build(manifest, changes);
    if (next != expected) await _updateChange(changes, target, next);
    return _snapshot(revision, WorkspaceStatus.current, changes);
  });

  Future<ReleasePreview> _prepare(
    String revision,
    FirmwareChange change,
    Map<EntryKey, FirmwareChange> changes,
  ) async {
    final manifest = await _manifest(revision);
    _validateDraft(manifest, changes, change);
    List<int>? binary;
    var includeBinary = false;
    if (change.filename case final filename?) {
      validateBinaryName(filename);
      final id = change.binaryId!;
      final file = _binaryFile(id);
      if (!await file.exists() || await file.length() > maxBinaryBytes) {
        throw const FirmwareProblem('未发布固件文件缺失或损坏，请重新选择固件。');
      }
      binary = await file.readAsBytes();
      if (pendingBinaryId(binary) != id) {
        throw const FirmwareProblem('未发布固件文件校验失败，请重新选择固件。');
      }
      includeBinary = true;
      for (final entry in await _firmwareTree(revision)) {
        final name = entry.name;
        if (name.toLowerCase() != filename.toLowerCase()) continue;
        if (name != filename || !_isRegularFile(entry)) {
          throw const FirmwareProblem('存在同名或仅大小写不同的固件路径，不能覆盖。');
        }
        if (!_equal(await _blob(revision, 'cyc/$filename'), binary)) {
          throw const FirmwareProblem('存在内容不同的同名固件。请重命名新文件后重试。');
        }
        includeBinary = false;
      }
    }
    final preview = manifest.prepare(
      branch: branch,
      revision: revision,
      change: change,
      binary: binary,
      includeBinary: includeBinary,
    );
    if (binary == null &&
        preview.filename != null &&
        firmwareChecksum(await _blob(revision, 'cyc/${preview.filename}')) !=
            preview.binaryChecksum) {
      throw const FirmwareProblem('现有固件与清单校验不一致，已停止发布。');
    }
    if (change.cleanFirmware) {
      final next = FirmwareManifest.read(
        preview.files[manifestPath]!,
        preview.files[checksumPath]!,
      );
      final candidates = preview.affectedEntries.values
          .map((entry) => entry.filename)
          .where(_isDirectBinaryReference)
          .toSet();
      for (final file in await _binaries(revision, next, changes.values)) {
        if (candidates.contains(file.filename) && file.deletionBlock == null) {
          preview.removedPaths.add('cyc/${file.filename}');
        }
      }
    }
    for (final path in [manifestPath, checksumPath]) {
      if (_equal(preview.files[path]!, await _blob(revision, path))) {
        preview.files.remove(path);
      }
    }
    if (preview.files.isEmpty) throw const FirmwareProblem('固件和版本没有变化，无需上传。');
    return preview;
  }

  bool _equal(List<int> first, List<int> second) {
    if (first.length != second.length) return false;
    for (var i = 0; i < first.length; i++) {
      if (first[i] != second[i]) return false;
    }
    return true;
  }

  Future<ReleasePreview> preview(FirmwareChange expected) => _locked(() async {
    await _verifyClone();
    final changes = await _readChanges();
    if (changes.values.any((change) => change.pendingCommit != null)) {
      throw const FirmwareProblem('请先处理已有的待推送提交。');
    }
    if (changes[expected.target] != expected) throw const ReviewRequired();
    return _prepare(await _head(), expected, changes);
  });

  Future<WorkspaceSnapshot> publish(
    ReleasePreview approved,
    String message, {
    required bool productionConfirmed,
    required bool rollbackConfirmed,
  }) => _locked(() async {
    final snapshot = await _sync();
    final change = snapshot.changes[approved.change.target];
    if (approved.branch != branch ||
        snapshot.revision != approved.revision ||
        snapshot.status != WorkspaceStatus.current ||
        change != approved.change) {
      throw const ReviewRequired();
    }
    final preview = await _prepare(
      snapshot.revision,
      change!,
      snapshot.changes,
    );
    if (preview.removedPaths.length != approved.removedPaths.length ||
        !preview.removedPaths.containsAll(approved.removedPaths)) {
      throw const ReviewRequired('可清理的固件已变化，请重新检查上传预览。');
    }
    if (message.trim().isEmpty || message.contains('\u0000')) {
      throw const FirmwareProblem('请输入有效的提交说明。');
    }
    if ((branch == FirmwareBranch.main && !productionConfirmed) ||
        (preview.rollback && !rollbackConfirmed)) {
      throw const FirmwareProblem('请先确认生产发布或同日／回退发布。');
    }
    final commit = await _commit(preview, message.trim());
    final changes = Map.of(snapshot.changes);
    await _updateChange(
      changes,
      approved.change.target,
      approved.change.revise(commit: commit),
    );
    await _advance(commit);
    return _push(
      commit,
      changes,
      approved.change.target,
      expectedParent: change.kind.deletes ? snapshot.revision : null,
    );
  });

  Future<String> _commit(ReleasePreview preview, String message) async {
    final temp = await root.createTemp('index-');
    final index = p.join(temp.path, 'index');
    try {
      // Build the commit without editing the checkout or depending on Git filters.
      await _git(['read-tree', preview.revision], index: index);
      for (final file in preview.files.entries) {
        final object = await _text([
          'hash-object',
          '-w',
          '--no-filters',
          '--stdin',
        ], input: file.value);
        await _git([
          'update-index',
          '--add',
          '--cacheinfo',
          '100644,$object,${file.key}',
        ], index: index);
      }
      await _removeIndexPaths(index, preview.removedPaths);
      final stagedManifest = await _manifestFromIndex(index);
      if (preview.filename case final filename?) {
        final target = stagedManifest.entry(preview.change.destination);
        if (target?.data['md5'] != preview.binaryChecksum ||
            target?.filename != filename ||
            firmwareChecksum(await _blob('', 'cyc/$filename', index: index)) !=
                preview.binaryChecksum) {
          throw const FirmwareProblem('待发布的文件与清单校验不一致，已停止提交。');
        }
      }
      await _verifyIndexPaths(
        index,
        preview.revision,
        preview.files.keys.toSet(),
        preview.removedPaths,
      );
      return await _commitTree(index, preview.revision, message);
    } finally {
      await temp.delete(recursive: true);
    }
  }

  Future<String> _commitTree(
    String index,
    String parent,
    String message,
  ) async {
    final tree = await _text(['write-tree'], index: index);
    return _text(
      ['commit-tree', tree, '-p', parent, '--no-gpg-sign', '-F', '-'],
      input: utf8.encode('$message\n'),
      author: true,
    );
  }

  Future<FirmwareManifest> _manifestFromIndex(String index) async =>
      FirmwareManifest.read(
        await _blob('', manifestPath, index: index),
        await _blob('', checksumPath, index: index),
      );

  Future<WorkspaceSnapshot> _push(
    String revision,
    Map<EntryKey, FirmwareChange> changes,
    EntryKey target, {
    String? expectedParent,
  }) async {
    await _pushRevision(revision, expectedParent: expectedParent);
    await _git(['update-ref', _upstream, revision]);
    await _updateChange(changes, target, null);
    return _snapshot(revision, WorkspaceStatus.current, changes);
  }

  Future<void> _pushRevision(String revision, {String? expectedParent}) async {
    await _git([
      'push',
      '--porcelain',
      '--no-verify',
      '--recurse-submodules=no',
      // The deletion commit is a direct child; this rejects branch rewinds or removal as well as advances.
      if (expectedParent != null)
        '--force-with-lease=$_branchRef:$expectedParent',
      '--',
      _remote,
      '$revision:$_branchRef',
    ], network: true);
  }

  Future<WorkspaceSnapshot> retryPush(
    FirmwareChange expected, {
    required bool productionConfirmed,
  }) => _locked(() async {
    final snapshot = await _sync();
    if (snapshot.status == WorkspaceStatus.current &&
        snapshot.changes[expected.target] == null) {
      return snapshot;
    }
    if (snapshot.status != WorkspaceStatus.pendingPush) {
      throw const FirmwareProblem('此提交不能直接重试推送。请先同步或恢复改动。');
    }
    if (snapshot.pendingPush != expected) throw const ReviewRequired();
    if (branch == FirmwareBranch.main && !productionConfirmed) {
      throw const FirmwareProblem('请先确认生产发布。');
    }
    return _push(
      snapshot.revision,
      Map.of(snapshot.changes),
      expected.target,
      expectedParent: expected.kind.deletes ? snapshot.publishedRevision : null,
    );
  });

  Future<WorkspaceSnapshot> recoverChange(FirmwareChange expected) =>
      _locked(() async {
        final snapshot = await _sync();
        if (snapshot.status != WorkspaceStatus.diverged ||
            snapshot.pendingPush != expected) {
          throw const FirmwareProblem('此条目没有需要恢复的分叉提交，请先重新同步。');
        }
        final remote = await _text(['rev-parse', _upstream]);
        await _manifest(remote);
        await _git([
          'update-ref',
          'refs/firmware-tool/recovery/${snapshot.revision}',
          snapshot.revision,
        ]);
        await _git(['reset', '--keep', remote]);
        final changes = Map.of(snapshot.changes);
        await _updateChange(changes, expected.target, expected.revise());
        return _snapshot(remote, WorkspaceStatus.current, changes);
      });
}
