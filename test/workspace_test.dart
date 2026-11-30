import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firmware_tool/firmware.dart';
import 'package:firmware_tool/workspace.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

Future<String> git(
  Directory cwd,
  List<String> args, {
  bool bare = false,
}) async {
  final result = await Process.run('git', [
    if (bare) '--git-dir=${cwd.path}',
    ...args,
  ], workingDirectory: cwd.path);
  expect(result.exitCode, 0, reason: 'Git $args: ${result.stderr}');
  return (result.stdout as String).trim();
}

void main() {
  late Directory temp;
  late Directory remote;
  late Directory writer;
  late Directory app;

  FirmwareWorkspace workspace(FirmwareBranch branch) =>
      FirmwareWorkspace(app, branch, remote: remote.path);

  Future<String> remoteGit(List<String> args) => git(remote, args, bare: true);

  setUp(() async {
    temp = await Directory.systemTemp.createTemp('firmware-test-');
    remote = await Directory(p.join(temp.path, 'origin')).create();
    writer = await Directory(p.join(temp.path, 'writer')).create();
    app = Directory(p.join(temp.path, 'app'));
    await git(remote, ['init', '--bare', '-b', 'main']);
    await git(writer, ['init', '-b', 'main']);
    await git(writer, ['config', 'user.name', 'Fixture']);
    await git(writer, ['config', 'user.email', 'fixture@example.invalid']);
    await git(writer, ['config', 'commit.gpgsign', 'false']);
    await git(writer, ['config', 'core.autocrlf', 'false']);
    final cyc = await Directory(p.join(writer.path, 'cyc')).create();
    await File(p.join(cyc.path, 'sample.bin')).writeAsBytes([1, 2, 3]);
    final manifest = utf8.encode(
      jsonEncode({
        'Controller': {
          'Normal': {
            'latest': '20261101',
            'url': 'sample.bin',
            'md5': firmwareChecksum([1, 2, 3]),
            'updateInfoFile': 'old.json',
          },
        },
      }),
    );
    await File(p.join(cyc.path, 'old.json')).writeAsString('{}');
    await File(p.join(cyc.path, 'firmware.json')).writeAsBytes(manifest);
    await File(
      p.join(cyc.path, 'firmware.md5'),
    ).writeAsString(firmwareChecksum(manifest));
    await git(writer, ['add', 'cyc']);
    await git(writer, ['commit', '-m', 'Initial firmware']);
    await git(writer, ['branch', 'test']);
    await git(writer, ['push', remote.path, 'main', 'test']);
  });

  tearDown(() async => temp.delete(recursive: true));

  ReleaseDraft draft(
    WorkspaceSnapshot snapshot, {
    String filename = 'sample-261127.bin',
    String version = '20261127',
  }) => ReleaseDraft(
    kind: EditKind.update,
    target: (device: 'Controller', variant: 'Normal'),
    filename: filename,
    binary: Uint8List.fromList([13, 10, 255, 0, 64]),
    version: version,
    baseRevision: snapshot.revision,
  );

  Future<String> advanceTest() async {
    await git(writer, ['checkout', 'test']);
    await git(writer, ['commit', '--allow-empty', '-m', 'Upstream update']);
    await git(writer, ['push', remote.path, 'test']);
    return git(writer, ['rev-parse', 'HEAD']);
  }

  test(
    'clones only requested branches, fast-forwards and pushes exactly the firmware change',
    () async {
      final test = workspace(FirmwareBranch.test);
      final initial = await test.sync();
      expect(await Directory(p.join(app.path, 'main')).exists(), isFalse);
      final upstream = await advanceTest();
      expect((await test.sync()).revision, upstream);
      final main = workspace(FirmwareBranch.main);
      expect((await main.sync()).revision, initial.revision);
      await main.saveDraft(draft(initial));
      final preview = await main.preview();
      await expectLater(
        main.publish(
          preview,
          'Release',
          productionConfirmed: false,
          rollbackConfirmed: false,
        ),
        throwsA(isA<FirmwareProblem>()),
      );
      final published = await main.publish(
        preview,
        'Release',
        productionConfirmed: true,
        rollbackConfirmed: false,
      );
      expect(published.draft, isNull);
      expect(await remoteGit(['rev-parse', 'main']), published.revision);
      expect(await remoteGit(['rev-parse', 'test']), upstream);
      expect(
        (await remoteGit([
          'diff-tree',
          '--no-commit-id',
          '--name-only',
          '-r',
          published.revision,
        ])).split('\n').toSet(),
        {manifestPath, checksumPath, 'cyc/sample-261127.bin'},
      );
      Future<List<int>> publishedBlob(String path) async {
        final result = await Process.run('git', [
          '--git-dir=${remote.path}',
          'cat-file',
          'blob',
          '${published.revision}:$path',
        ], stdoutEncoding: null);
        expect(result.exitCode, 0, reason: '${result.stderr}');
        return result.stdout as List<int>;
      }

      final binary = await publishedBlob('cyc/sample-261127.bin');
      expect(binary, [13, 10, 255, 0, 64]);
      final manifest = FirmwareManifest.read(
        await publishedBlob(manifestPath),
        await publishedBlob(checksumPath),
      );
      expect(
        manifest.devices['Controller']!['Normal']!.data['md5'],
        firmwareChecksum(binary),
      );
      expect(utf8.decode(await publishedBlob('cyc/old.json')), '{}');
    },
  );

  test(
    'requires a new review after remote changes, keeps a rejected commit and retries it',
    () async {
      final test = workspace(FirmwareBranch.test);
      final initial = await test.sync();
      await test.saveDraft(draft(initial));
      final stale = await test.preview();
      await advanceTest();
      await expectLater(
        test.publish(
          stale,
          'Release',
          productionConfirmed: false,
          rollbackConfirmed: false,
        ),
        throwsA(isA<ReviewRequired>()),
      );
      expect((await test.cached())?.draft?.filename, 'sample-261127.bin');
      final fresh = await test.preview();
      await remoteGit(['config', 'receive.maxInputSize', '1']);
      await expectLater(
        test.publish(
          fresh,
          'Release',
          productionConfirmed: false,
          rollbackConfirmed: false,
        ),
        throwsA(isA<FirmwareProblem>()),
      );
      final reopened = workspace(FirmwareBranch.test);
      final pending = await reopened.sync();
      expect(pending.status, WorkspaceStatus.pendingPush);
      expect(pending.draft?.pendingCommit, pending.revision);
      await remoteGit(['config', '--unset', 'receive.maxInputSize']);
      final pushed = await reopened.retryPush(productionConfirmed: false);
      expect(pushed.revision, pending.revision);
      expect(await remoteGit(['rev-parse', 'test']), pending.revision);
      expect(pushed.draft, isNull);
    },
  );

  test(
    'blocks overwrites and divergent pushes, and preserves the abandoned commit on recovery',
    () async {
      final test = workspace(FirmwareBranch.test);
      final initial = await test.sync();
      await test.saveDraft(draft(initial, filename: 'sample.bin'));
      await expectLater(test.preview(), throwsA(isA<FirmwareProblem>()));
      await test.saveDraft(draft(initial, version: '20261101'));
      final preview = await test.preview();
      expect(preview.rollback, isTrue);
      await expectLater(
        test.publish(
          preview,
          'Rollback',
          productionConfirmed: false,
          rollbackConfirmed: false,
        ),
        throwsA(isA<FirmwareProblem>()),
      );
      await remoteGit(['config', 'receive.maxInputSize', '1']);
      await expectLater(
        test.publish(
          preview,
          'Rollback',
          productionConfirmed: false,
          rollbackConfirmed: true,
        ),
        throwsA(isA<FirmwareProblem>()),
      );
      final oldCommit = (await test.sync()).revision;
      await remoteGit(['config', '--unset', 'receive.maxInputSize']);
      final upstream = await advanceTest();
      expect((await test.sync()).status, WorkspaceStatus.diverged);
      await expectLater(
        test.retryPush(productionConfirmed: false),
        throwsA(isA<FirmwareProblem>()),
      );
      final restored = await test.recoverDraft();
      expect(restored.revision, upstream);
      expect(restored.status, WorkspaceStatus.current);
      expect(restored.draft?.filename, preview.draft.filename);
      expect(restored.draft?.pendingCommit, isNull);
      expect(
        await git(Directory(p.join(app.path, 'test')), [
          'rev-parse',
          'refs/firmware-tool/recovery/$oldCommit',
        ]),
        oldCommit,
      );
    },
  );
}
