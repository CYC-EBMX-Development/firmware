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
  const normal = (device: 'Controller', variant: 'Normal');
  const pro = (device: 'Controller', variant: 'Pro');
  final sample = Uint8List.fromList([13, 10, 255, 0, 64]);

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
          'Pro': {
            'latest': '20261101',
            'url': 'sample.bin',
            'md5': firmwareChecksum([1, 2, 3]),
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

  Future<WorkspaceSnapshot> saveFirmware(
    FirmwareWorkspace workspace,
    WorkspaceSnapshot snapshot, {
    String filename = 'sample-261127.bin',
    String version = '20261127',
  }) => workspace.saveFirmware(
    kind: EditKind.update,
    target: normal,
    filename: filename,
    binary: sample,
    version: version,
    baseRevision: snapshot.revision,
    expected: snapshot.changes[normal],
  );

  Future<WorkspaceSnapshot> saveDate(
    FirmwareWorkspace workspace,
    WorkspaceSnapshot snapshot,
    EntryKey target,
  ) => workspace.saveDate(
    target: target,
    version: '20261125',
    baseRevision: snapshot.revision,
    expected: snapshot.changes[target],
  );

  Future<String> advanceTest() async {
    await git(writer, ['checkout', 'test']);
    await git(writer, ['commit', '--allow-empty', '-m', 'Upstream update']);
    await git(writer, ['push', remote.path, 'test']);
    return git(writer, ['rev-parse', 'HEAD']);
  }

  test(
    'sync distinguishes a usable local snapshot from a total failure',
    () async {
      final workspaceWithCache = workspace(FirmwareBranch.test);
      final initial = await workspaceWithCache.syncWithFallback();
      expect(initial.problem, isNull);

      final offline = await remote.rename(p.join(temp.path, 'origin-offline'));
      try {
        final fallback = await workspaceWithCache.syncWithFallback();
        expect(fallback.snapshot.revision, initial.snapshot.revision);
        expect(fallback.problem, contains('fetch'));
        await expectLater(
          workspace(FirmwareBranch.main).syncWithFallback(),
          throwsA(
            isA<FirmwareProblem>().having(
              (error) => error.message,
              'message',
              contains('clone'),
            ),
          ),
        );
      } finally {
        await offline.rename(remote.path);
      }

      expect((await workspaceWithCache.syncWithFallback()).problem, isNull);
    },
  );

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
      final staged = await saveFirmware(main, initial);
      final preview = await main.preview(staged.changes[normal]!);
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
      expect(published.changes, isEmpty);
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
      final staged = await saveFirmware(test, initial);
      final unrelated = (await saveDate(test, staged, pro)).changes[pro]!;
      final stale = await test.preview(staged.changes[normal]!);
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
      expect(
        (await test.cached())?.changes[normal]?.filename,
        'sample-261127.bin',
      );
      final fresh = await test.preview(stale.change);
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
      expect(pending.pendingPush?.pendingCommit, pending.revision);
      expect(pending.manifest.entry(normal)?.filename, 'sample.bin');
      expect(pending.changes[pro], unrelated);
      await expectLater(
        reopened.preview(unrelated),
        throwsA(isA<FirmwareProblem>()),
      );
      await remoteGit(['config', '--unset', 'receive.maxInputSize']);
      final pushed = await reopened.retryPush(
        pending.pendingPush!,
        productionConfirmed: false,
      );
      expect(pushed.revision, pending.revision);
      expect(await remoteGit(['rev-parse', 'test']), pending.revision);
      expect(pushed.changes, {pro: unrelated});
    },
  );

  test(
    'blocks overwrites and divergent pushes, and preserves the abandoned commit on recovery',
    () async {
      final test = workspace(FirmwareBranch.test);
      final initial = await test.sync();
      final conflict = await saveFirmware(
        test,
        initial,
        filename: 'sample.bin',
      );
      await expectLater(
        test.preview(conflict.changes[normal]!),
        throwsA(isA<FirmwareProblem>()),
      );
      final staged = await saveFirmware(test, conflict, version: '20261101');
      final unrelated = (await saveDate(test, staged, pro)).changes[pro]!;
      final preview = await test.preview(staged.changes[normal]!);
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
      final diverged = await test.sync();
      expect(diverged.status, WorkspaceStatus.diverged);
      await expectLater(
        test.retryPush(diverged.pendingPush!, productionConfirmed: false),
        throwsA(isA<FirmwareProblem>()),
      );
      final restored = await test.recoverChange(diverged.pendingPush!);
      expect(restored.revision, upstream);
      expect(restored.status, WorkspaceStatus.current);
      expect(restored.changes[normal], preview.change);
      expect(restored.pendingPush, isNull);
      expect(restored.changes[pro], unrelated);
      expect(
        await git(Directory(p.join(app.path, 'test')), [
          'rev-parse',
          'refs/firmware-tool/recovery/$oldCommit',
        ]),
        oldCommit,
      );
    },
  );

  test(
    'persists multiple rows and publishes only the selected date change',
    () async {
      final test = workspace(FirmwareBranch.test);
      final initial = await test.sync();
      final staged = await saveFirmware(test, initial);
      final withDate = await saveDate(test, staged, pro);
      final reopened = workspace(FirmwareBranch.test);
      expect((await reopened.sync()).changes, withDate.changes);
      expect((await workspace(FirmwareBranch.main).sync()).changes, isEmpty);
      final stale = await reopened.preview(withDate.changes[pro]!);
      final revised = await reopened.saveDate(
        target: pro,
        version: '20261126',
        baseRevision: initial.revision,
        expected: stale.change,
      );
      await expectLater(
        reopened.publish(
          stale,
          'Stale date',
          productionConfirmed: false,
          rollbackConfirmed: false,
        ),
        throwsA(isA<ReviewRequired>()),
      );
      final preview = await reopened.preview(revised.changes[pro]!);
      expect(preview.files.keys.toSet(), {manifestPath, checksumPath});
      final published = await reopened.publish(
        preview,
        'Change date',
        productionConfirmed: false,
        rollbackConfirmed: false,
      );
      expect(published.manifest.entry(pro)?.version, '20261126');
      expect(
        published.manifest.entry(normal)?.data,
        initial.manifest.entry(normal)?.data,
      );
      expect(published.changes, staged.changes);
      expect(
        (await reopened.discardChange(staged.changes[normal]!)).changes,
        isEmpty,
      );
      expect((await reopened.sync()).changes, isEmpty);
      expect(
        (await remoteGit([
          'diff-tree',
          '--no-commit-id',
          '--name-only',
          '-r',
          'test',
        ])).split('\n').toSet(),
        {manifestPath, checksumPath},
      );
    },
  );

  test(
    'migrates a legacy draft with a pending commit and does not recreate it',
    () async {
      final test = workspace(FirmwareBranch.test);
      final initial = await test.sync();
      final staged = await saveFirmware(test, initial);
      final preview = await test.preview(staged.changes[normal]!);
      await remoteGit(['config', 'receive.maxInputSize', '1']);
      await expectLater(
        test.publish(
          preview,
          'Queued',
          productionConfirmed: false,
          rollbackConfirmed: false,
        ),
        throwsA(isA<FirmwareProblem>()),
      );
      final pending = await test.sync();
      final metadata = File(p.join(app.path, 'test-changes.json'));
      final legacy = File(p.join(app.path, 'test-draft.json'));
      await legacy.writeAsString(
        jsonEncode(
          {...pending.pendingPush!.toJson(), 'binary': base64Encode(sample)}
            ..remove('binaryId'),
        ),
      );
      await metadata.delete();
      await File(
        p.join(app.path, 'test-binaries', pendingBinaryId(sample)),
      ).delete();
      final migrated = await test.sync();
      expect(migrated.pendingPush, pending.pendingPush);
      expect(await legacy.exists(), isFalse);
      await remoteGit(['config', '--unset', 'receive.maxInputSize']);
      await test.retryPush(migrated.pendingPush!, productionConfirmed: false);
      expect((await test.sync()).changes, isEmpty);
    },
  );
}
