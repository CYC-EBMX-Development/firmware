import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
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

  test('editing a variant can rename and date an existing replacement draft', () async {
    final test = workspace(FirmwareBranch.test);
    final initial = await test.sync();
    final staged = await saveFirmware(test, initial);
    final draft = staged.changes[normal]!;
    final edited = await test.saveVariant(
      target: normal,
      kind: EditKind.update,
      name: 'Standard',
      version: '20261128',
      baseRevision: staged.revision,
      expected: draft,
    );
    final change = edited.changes[normal]!;
    expect(change.binaryId, draft.binaryId);
    final preview = await test.preview(change);
    expect(preview.files['cyc/${draft.filename}'], sample);
    final published = await test.publish(
      preview,
      'Publish renamed variant and replacement',
      productionConfirmed: false,
      rollbackConfirmed: false,
    );
    expect(published.manifest.entry(normal), isNull);
    expect(
      published.manifest.devices['Controller']!['Standard']!.data,
      {
        'latest': '20261128',
        'url': draft.filename,
        'md5': firmwareChecksum(sample),
      },
    );
    expect(published.manifest.entry(pro)!.data, initial.manifest.entry(pro)!.data);
  });

  Future<String> advanceTest({String? base}) async {
    await git(writer, ['checkout', 'test']);
    if (base != null) await git(writer, ['merge', '--ff-only', base]);
    await git(writer, ['commit', '--allow-empty', '-m', 'Upstream update']);
    await git(writer, ['push', remote.path, 'test']);
    return git(writer, ['rev-parse', 'HEAD']);
  }

  Future<String> publishHistory() async {
    await File(p.join(writer.path, 'cyc', 'archived.BIN')).writeAsBytes(sample);
    final nested = await Directory(p.join(writer.path, 'cyc', 'nested'))
        .create();
    await File(p.join(nested.path, 'not-in-inventory.bin'))
        .writeAsBytes(sample);
    await git(writer, ['add', 'cyc']);
    await git(writer, ['commit', '-m', 'Add historical files']);
    await git(writer, ['push', remote.path, 'main', 'HEAD:test']);
    return git(writer, ['rev-parse', 'HEAD']);
  }

  test(
    'renames variants and devices without changing firmware metadata',
    () async {
      final main = workspace(FirmwareBranch.main);
      final initial = await main.sync();
      const device = (device: 'Controller', variant: null);
      Future<WorkspaceSnapshot> renameVariant(String name) => main.saveVariant(
        target: normal,
        kind: EditKind.update,
        name: name,
        version: '20261101',
        baseRevision: initial.revision,
        expected: null,
      );
      await expectLater(renameVariant('Pro'), throwsA(isA<FirmwareProblem>()));
      final saved = await renameVariant('Standard');
      Future<WorkspaceSnapshot> renameDevice() => main.saveStructure(
        target: device,
        kind: EditKind.renameDevice,
        baseRevision: saved.revision,
        newName: 'New Controller',
      );
      await expectLater(renameDevice(), throwsA(isA<FirmwareProblem>()));
      final variantPreview = await main.preview(saved.changes[normal]!);
      expect(variantPreview.rollback, isFalse);
      expect(
        variantPreview.files.keys,
        unorderedEquals([manifestPath, checksumPath]),
      );
      await main.publish(
        variantPreview,
        'Rename variant',
        productionConfirmed: true,
        rollbackConfirmed: false,
      );
      final deviceDraft = await main.saveStructure(
        target: device,
        kind: EditKind.renameDevice,
        baseRevision: (await main.sync()).revision,
        newName: 'New Controller',
      );
      final reopened = workspace(FirmwareBranch.main);
      final persisted = (await reopened.sync()).changes[device]!;
      expect(persisted, deviceDraft.changes[device]);
      final result = await reopened.publish(
        await reopened.preview(persisted),
        'Rename device',
        productionConfirmed: true,
        rollbackConfirmed: false,
      );
      expect(result.manifest.devices.keys, ['New Controller']);
      expect(
        result.manifest.devices['New Controller']!['Standard']!.data,
        initial.manifest.entry(normal)!.data,
      );
      expect(result.binaries.single.objectId, initial.binaries.single.objectId);
    },
  );

  test('deletion preserves a shared blob and keeps an empty device when cleanup is off', () async {
    final test = workspace(FirmwareBranch.test);
    final initial = await test.sync();
    final first = await test.saveStructure(
      target: normal,
      kind: EditKind.deleteVariant,
      baseRevision: initial.revision,
      cleanFirmware: true,
    );
    expect(await remoteGit(['rev-parse', 'test']), initial.revision);
    final preview = await test.preview(first.changes[normal]!);
    expect(preview.removedPaths, isEmpty);
    final remaining = await test.publish(
      preview,
      'Delete shared variant',
      productionConfirmed: false,
      rollbackConfirmed: false,
    );
    final last = await test.saveStructure(
      target: pro,
      kind: EditKind.deleteVariant,
      baseRevision: remaining.revision,
    );
    final result = await test.publish(
      await test.preview(last.changes[pro]!),
      'Delete last variant',
      productionConfirmed: false,
      rollbackConfirmed: false,
    );
    expect(result.manifest.devices.keys, ['Controller']);
    expect(result.manifest.devices['Controller'], isEmpty);
    expect(result.binaries.single.filename, 'sample.bin');
    expect(result.binaries.single.usage, FirmwareUsage.unused);
  });

  test('device deletion reviews draft reservations and publishes cleanup atomically', () async {
    final test = workspace(FirmwareBranch.test);
    final initial = await test.sync();
    const device = (device: 'Controller', variant: null);
    final staged = await test.saveStructure(
      target: device,
      kind: EditKind.deleteDevice,
      baseRevision: initial.revision,
      cleanFirmware: true,
    );
    final deletion = staged.changes[device]!;
    final approved = await test.preview(deletion);
    expect(approved.affectedEntries.keys, unorderedEquals(['Normal', 'Pro']));
    expect(approved.removedPaths, {'cyc/sample.bin'});
    const other = (device: 'Other', variant: 'Normal');
    final reserved = await test.saveFirmware(
      target: other,
      kind: EditKind.addDevice,
      version: '20261101',
      filename: 'sample.bin',
      binary: Uint8List.fromList([1, 2, 3]),
      baseRevision: initial.revision,
      expected: null,
    );
    await expectLater(
      test.publish(
        approved,
        'Delete device',
        productionConfirmed: false,
        rollbackConfirmed: false,
      ),
      throwsA(isA<ReviewRequired>()),
    );
    expect((await test.preview(deletion)).removedPaths, isEmpty);
    await test.discardChange(reserved.changes[other]!);
    final result = await test.publish(
      await test.preview(deletion),
      'Delete device and release blob',
      productionConfirmed: false,
      rollbackConfirmed: false,
    );
    expect(result.manifest.devices, isEmpty);
    expect(result.binaries, isEmpty);
    final diff = await remoteGit([
      'diff-tree',
      '--no-commit-id',
      '--name-status',
      '-r',
      'test',
    ]);
    expect(
      diff.split('\n'),
      unorderedEquals([
        'M\t$manifestPath',
        'M\t$checksumPath',
        'D\tcyc/sample.bin',
      ]),
    );
    expect(await remoteGit(['show', 'test:cyc/old.json']), '{}');
    expect(await remoteGit(['rev-parse', 'main']), initial.revision);
  });

  test(
    'recovers a deletion instead of retrying against a rewound branch',
    () async {
      final test = workspace(FirmwareBranch.test);
      final original = await test.sync();
      await advanceTest();
      final upstream = await test.sync();
      final staged = await test.saveStructure(
        target: normal,
        kind: EditKind.deleteVariant,
        baseRevision: upstream.revision,
        cleanFirmware: true,
      );
      final draft = staged.changes[normal]!;
      final preview = await test.preview(draft);
      await remoteGit(['config', 'receive.maxInputSize', '1']);
      await expectLater(
        test.publish(
          preview,
          'Delete variant',
          productionConfirmed: false,
          rollbackConfirmed: false,
        ),
        throwsA(isA<FirmwareProblem>()),
      );
      await remoteGit(['config', '--unset', 'receive.maxInputSize']);
      await remoteGit(['update-ref', 'refs/heads/test', original.revision]);
      final diverged = await test.sync();
      expect(diverged.status, WorkspaceStatus.diverged);
      await expectLater(
        test.retryPush(diverged.pendingPush!, productionConfirmed: false),
        throwsA(isA<FirmwareProblem>()),
      );
      final recovered = await test.recoverChange(diverged.pendingPush!);
      expect(recovered.changes[normal], draft);
      expect((await test.preview(draft)).revision, original.revision);
      expect(await remoteGit(['rev-parse', 'test']), original.revision);
    },
  );

  test('reselecting the original firmware repairs a corrupt draft', () async {
    final workspaceWithDraft = workspace(FirmwareBranch.test);
    final initial = await workspaceWithDraft.sync();
    final saved = await saveFirmware(workspaceWithDraft, initial);
    final draft = saved.changes[normal]!;
    final binary = File(p.join(app.path, 'test-binaries', draft.binaryId!));
    await binary.writeAsBytes(List.filled(sample.length, 0));
    await expectLater(
      workspaceWithDraft.preview(draft),
      throwsA(isA<FirmwareProblem>()),
    );

    final repaired = await saveFirmware(workspaceWithDraft, saved);
    expect(repaired.changes[normal], draft);
    final preview = await workspaceWithDraft.preview(draft);
    expect(preview.files['cyc/${draft.filename}'], sample);
  });

  test(
    'lists regular binaries and downloads exact bytes from an offline snapshot',
    () async {
      await publishHistory();
      final test = workspace(FirmwareBranch.test);
      await test.sync();
      final offline = await remote.rename(p.join(temp.path, 'origin-offline'));
      try {
        final result = await test.syncWithFallback();
        expect(result.problem, isNotNull);
        final snapshot = result.snapshot;
        final [archive, current] = snapshot.binaries;
        expect(archive.filename, 'archived.BIN');
        expect(archive.usage, FirmwareUsage.unused);
        expect(current.filename, 'sample.bin');
        expect(current.references, [normal, pro]);
        expect(current.usage, FirmwareUsage.inUse);
        final output = File(p.join(temp.path, 'download.BIN'));
        await test.downloadBinary(snapshot, archive, output);
        expect(await output.readAsBytes(), sample);
        await test.downloadBinary(snapshot, current, output);
        expect(await output.readAsBytes(), [1, 2, 3]);
        final zip = File(p.join(temp.path, 'download.zip'));
        await test.downloadZip(snapshot, [archive, current], zip);
        final contents = ZipDecoder().decodeBytes(await zip.readAsBytes());
        expect(
          {for (final file in contents) file.name: file.content},
          {
            'archived.BIN': sample,
            'sample.bin': [1, 2, 3],
          },
        );
        await expectLater(
          test.downloadBinary(
            snapshot,
            archive,
            File(p.join(app.path, 'protected.bin')),
          ),
          throwsA(
            isA<FirmwareProblem>().having(
              (error) => error.message,
              'message',
              contains('应用工作区'),
            ),
          ),
        );
      } finally {
        await offline.rename(remote.path);
      }
    },
  );

  test('deletes only the selected blob on one branch and preserves history and drafts', () async {
    final previous = await publishHistory();
    final test = workspace(FirmwareBranch.test);
    final reviewed = await saveDate(test, await test.sync(), pro);
    final archive = reviewed.binaries.first;
    final result = await test.deleteBinary(reviewed, archive);
    expect(result.binaries.map((file) => file.filename), ['sample.bin']);
    expect(result.changes, reviewed.changes);
    expect(await remoteGit(['rev-parse', 'test^']), previous);
    expect(await remoteGit(['rev-parse', 'main']), previous);
    expect(
      await remoteGit([
        'diff-tree',
        '--no-commit-id',
        '--name-status',
        '-r',
        'test',
      ]),
      'D\tcyc/archived.BIN',
    );
    expect(
      await remoteGit(['rev-parse', 'test^:cyc/archived.BIN']),
      archive.objectId,
    );
  });

  test('batch deletion validates every file and commits exactly the approved paths once', () async {
    await publishHistory();
    await File(p.join(writer.path, 'cyc', 'old-extra.bin'))
        .writeAsBytes(sample);
    await git(writer, ['add', 'cyc/old-extra.bin']);
    await git(writer, ['commit', '-m', 'Add another historical file']);
    await git(writer, ['push', remote.path, 'main', 'HEAD:test']);
    final before = await remoteGit(['rev-parse', 'test']);
    final test = workspace(FirmwareBranch.test);
    final reviewed = await test.sync();
    final [archive, extra, active] = reviewed.binaries;
    await expectLater(
      test.deleteBinaries(reviewed, [archive, active]),
      throwsA(isA<FirmwareProblem>()),
    );
    expect(await remoteGit(['rev-parse', 'test']), before);
    await remoteGit(['config', 'receive.maxInputSize', '1']);
    await expectLater(
      test.deleteBinaries(reviewed, [extra, archive]),
      throwsA(isA<FirmwareProblem>()),
    );
    expect(await remoteGit(['rev-parse', 'test']), before);
    expect((await test.cached())?.revision, before);
    await remoteGit(['config', '--unset', 'receive.maxInputSize']);
    final result = await test.deleteBinaries(reviewed, [extra, archive]);
    expect(result.binaries.map((file) => file.filename), [active.filename]);
    expect(await remoteGit(['rev-parse', 'main']), before);
    expect(await remoteGit(['rev-parse', 'test^']), before);
    expect(
      (await remoteGit([
        'diff-tree',
        '--no-commit-id',
        '--name-status',
        '-r',
        'test',
      ])).split('\n').toSet(),
      {'D\tcyc/archived.BIN', 'D\tcyc/old-extra.bin'},
    );
  });

  test(
    'refuses deletion for manifest references and drafts saved after review',
    () async {
      final previous = await publishHistory();
      final test = workspace(FirmwareBranch.test);
      final reviewed = await test.sync();
      final [archive, current] = reviewed.binaries;
      await expectLater(
        test.deleteBinary(reviewed, current),
        throwsA(
          isA<FirmwareProblem>().having(
            (error) => error.message,
            'message',
            contains('清单引用'),
          ),
        ),
      );
      final drafted = await saveFirmware(
        test,
        reviewed,
        filename: 'archived.BIN',
      );
      expect(drafted.binaries.first.usage, FirmwareUsage.unused);
      expect(drafted.binaries.first.reservedByDraft, isTrue);
      await expectLater(
        test.deleteBinary(reviewed, archive),
        throwsA(
          isA<FirmwareProblem>().having(
            (error) => error.message,
            'message',
            contains('草稿占用'),
          ),
        ),
      );
      expect(await remoteGit(['rev-parse', 'test']), previous);
    },
  );

  test(
    'does not classify a case-mismatched manifest reference as unused',
    () async {
      await publishHistory();
      final manifestFile = File(p.join(writer.path, manifestPath));
      final manifest = utf8.encode(
        (await manifestFile.readAsString()).replaceFirst(
          'sample.bin',
          'ARCHIVED.bin',
        ),
      );
      await manifestFile.writeAsBytes(manifest);
      await File(p.join(writer.path, checksumPath))
          .writeAsString(firmwareChecksum(manifest));
      await git(writer, ['add', manifestPath, checksumPath]);
      await git(writer, ['commit', '-m', 'Add ambiguous reference']);
      await git(writer, ['push', remote.path, 'HEAD:test']);
      final test = workspace(FirmwareBranch.test);
      final reviewed = await test.sync();
      final archive = reviewed.binaries.first;
      expect(archive.usage, FirmwareUsage.unknown);
      await expectLater(
        test.deleteBinary(reviewed, archive),
        throwsA(
          isA<FirmwareProblem>().having(
            (error) => error.message,
            'message',
            contains('引用无法确认'),
          ),
        ),
      );
      expect(await remoteGit(['rev-parse', 'test']), reviewed.revision);
    },
  );

  test(
    'does not delete a possible target of a referred symbolic link',
    () async {
      await publishHistory();
      await Link(p.join(writer.path, 'cyc', 'alias.bin')).create('archived.BIN');
      final manifestFile = File(p.join(writer.path, manifestPath));
      final manifest = utf8.encode(
        (await manifestFile.readAsString()).replaceFirst('sample.bin', 'alias.bin'),
      );
      await manifestFile.writeAsBytes(manifest);
      await File(p.join(writer.path, checksumPath))
          .writeAsString(firmwareChecksum(manifest));
      await git(writer, ['add', manifestPath, checksumPath, 'cyc/alias.bin']);
      await git(writer, ['commit', '-m', 'Reference a symbolic link']);
      await git(writer, ['push', remote.path, 'HEAD:test']);
      final test = workspace(FirmwareBranch.test);
      final reviewed = await test.sync();
      expect(reviewed.binaries.map((file) => file.filename), [
        'archived.BIN',
        'sample.bin',
      ]);
      expect(reviewed.binaries.first.usage, FirmwareUsage.unknown);
      await expectLater(
        test.deleteBinary(reviewed, reviewed.binaries.first),
        throwsA(
          isA<FirmwareProblem>().having(
            (error) => error.message,
            'message',
            contains('引用无法确认'),
          ),
        ),
      );
    },
    skip: Platform.isWindows,
  );

  test('requires new review after remote updates and leaves no pending deletion if push fails', () async {
    final previous = await publishHistory();
    final test = workspace(FirmwareBranch.test);
    final reviewed = await test.sync();
    final upstream = await advanceTest(base: previous);
    await expectLater(
      test.deleteBinary(reviewed, reviewed.binaries.first),
      throwsA(isA<ReviewRequired>()),
    );
    final refreshed = (await test.cached())!;
    expect(refreshed.revision, upstream);
    await remoteGit(['config', 'receive.maxInputSize', '1']);
    await expectLater(
      test.deleteBinary(refreshed, refreshed.binaries.first),
      throwsA(
        isA<FirmwareProblem>().having(
          (error) => error.message,
          'message',
          contains('未确认远端已删除'),
        ),
      ),
    );
    final after = await test.sync();
    expect(after.revision, upstream);
    expect(after.status, WorkspaceStatus.current);
    expect(after.binaries.first.objectId, refreshed.binaries.first.objectId);
    expect(await remoteGit(['rev-parse', 'test']), upstream);
  });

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
