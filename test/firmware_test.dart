import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:firmware_tool/firmware.dart';
import 'package:firmware_tool/local_firmware.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  const document = '''
{
  "Controller": {
    "Normal": {"latest":"20260618","url":"old.bin","md5":"not-used","updateInfoFile":"old.json","other":42},
    "Pro": {"latest":"20260619","url":"pro.bin","md5":"not-used","updateInfoFile":"old.json"}
  }
}
''';
  late FirmwareManifest manifest;
  final bytes = utf8.encode(document);
  setUp(() {
    manifest = FirmwareManifest.read(
      bytes,
      ascii.encode('${firmwareChecksum(bytes)}\n'),
    );
  });

  test('detects an unambiguous date without guessing from other digits', () {
    expect(versionFromFilename('M3_OQC_260714V01.bin'), '20260714');
    expect(versionFromFilename('M3-20240229.bin'), '20240229');
    expect(versionFromFilename('M3-20240229-240229.bin'), '20240229');
    expect(versionFromFilename('M3-20250229.bin'), isNull);
    expect(versionFromFilename('M3-260714-260715.bin'), isNull);
    expect(versionFromFilename('M3-126071401.bin'), isNull);
  });

  test(
    'renames the selected file on disk without changing the bytes',
    () async {
      final temp = await Directory.systemTemp.createTemp('firmware-rename-');
      addTearDown(() => temp.delete(recursive: true));
      final source = await File(p.join(temp.path, 'original.bin'))
          .writeAsString('firmware');
      final renamed = await withLocalFirmwareName(source, 'renamed.bin', (
        file,
      ) async {
        expect(await file.readAsString(), 'firmware');
        return file;
      });
      expect(await source.exists(), isFalse);
      expect(renamed.path, p.join(temp.path, 'renamed.bin'));
      await withLocalFirmwareName(renamed, 'Renamed.bin', (_) async {});
      expect(
        await temp.list().map((entry) => p.basename(entry.path)).toList(),
        ['Renamed.bin'],
      );
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );

  test(
    'preserves existing files and restores the original name if saving fails',
    () async {
      final temp = await Directory.systemTemp.createTemp('firmware-rename-');
      addTearDown(() => temp.delete(recursive: true));
      final source = await File(p.join(temp.path, 'original.bin'))
          .writeAsString('firmware');
      final existing = await File(p.join(temp.path, 'existing.bin'))
          .writeAsString('other');
      await expectLater(
        withLocalFirmwareName<void>(
          source,
          'existing.bin',
          (_) async => fail('Saving a collision'),
        ),
        throwsA(
          isA<FirmwareProblem>().having(
            (error) => error.message,
            'message',
            contains('不会覆盖'),
          ),
        ),
      );
      expect(await existing.readAsString(), 'other');
      const problem = FirmwareProblem('保存失败');
      await expectLater(
        withLocalFirmwareName<void>(
          source,
          'renamed.bin',
          (_) async => throw problem,
        ),
        throwsA(same(problem)),
      );
      expect(await source.readAsString(), 'firmware');
      expect(await File(p.join(temp.path, 'renamed.bin')).exists(), isFalse);
    },
    skip: !Platform.isWindows && !Platform.isMacOS,
  );

  final binary = Uint8List.fromList([0, 1, 2, 255]);
  FirmwareChange change(EditKind kind, EntryKey target, String version) => (
    kind: kind,
    target: target,
    filename: 'new.bin',
    binaryId: pendingBinaryId(binary),
    version: version,
    baseRevision: 'base',
    pendingCommit: null,
  );

  test('updates only the selected entry and computes both checksums', () {
    final preview = manifest.prepare(
      branch: FirmwareBranch.test,
      revision: 'base',
      change: change(EditKind.update, (
        device: 'Controller',
        variant: 'Normal',
      ), '20260618'),
      binary: binary,
      includeBinary: true,
    );
    expect(preview.rollback, isTrue);
    final releasedBinary = preview.files['cyc/new.bin']!;
    final data = preview.files[manifestPath]!;
    final checksum = preview.files[checksumPath]!;
    expect(ascii.decode(checksum), firmwareChecksum(data));
    final next = FirmwareManifest.read(data, checksum);
    final target = next.devices['Controller']!['Normal']!;
    expect(target.data, {
      'latest': '20260618',
      'url': 'new.bin',
      'md5': firmwareChecksum(releasedBinary),
      'other': 42,
    });
    expect(
      next.devices['Controller']!['Pro']!.data,
      manifest.devices['Controller']!['Pro']!.data,
    );
  });

  test('main rejects rollback but can add a device or variant', () {
    ReleasePreview prepare(FirmwareChange change) => manifest.prepare(
      branch: FirmwareBranch.main,
      revision: 'base',
      change: change,
      binary: binary,
      includeBinary: true,
    );
    expect(
      () => prepare(
        change(EditKind.update, (
          device: 'Controller',
          variant: 'Normal',
        ), '20260618'),
      ),
      throwsA(isA<FirmwareProblem>()),
    );
    final preview = prepare(
      change(EditKind.addVariant, (
        device: 'Controller',
        variant: 'Plus',
      ), '20260101'),
    );
    expect(preview.previous, isNull);
    expect(preview.rollback, isFalse);
    expect(
      prepare(
        change(EditKind.addDevice, (
          device: 'New',
          variant: 'Normal',
        ), '20260101'),
      ).previous,
      isNull,
    );
    expect(
      () => prepare(
        change(EditKind.addDevice, (
          device: 'Controller',
          variant: 'Plus',
        ), '20260101'),
      ),
      throwsA(isA<FirmwareProblem>()),
    );
  });

  test('date-only edits keep the original entry fields and reject a no-op', () {
    const target = (device: 'Controller', variant: 'Normal');
    const FirmwareChange edit = (
      kind: EditKind.update,
      target: target,
      filename: null,
      binaryId: null,
      version: '20260620',
      baseRevision: 'base',
      pendingCommit: null,
    );
    ReleasePreview prepare(FirmwareChange change) => manifest.prepare(
      branch: FirmwareBranch.test,
      revision: 'base',
      change: change,
      binary: null,
      includeBinary: false,
    );
    final preview = prepare(edit);
    expect(preview.files.keys.toSet(), {manifestPath, checksumPath});
    final released = FirmwareManifest.read(
      preview.files[manifestPath]!,
      preview.files[checksumPath]!,
    );
    expect(released.entry(target)?.data, {
      ...manifest.entry(target)!.data,
      'latest': '20260620',
    });
    expect(
      () => prepare(edit.revise(version: '20260618')),
      throwsA(isA<FirmwareProblem>()),
    );
  });

  test('rejects unsafe Windows names and a mismatched manifest checksum', () {
    expect(
      () => validateBinaryName('CON.bin'),
      throwsA(isA<FirmwareProblem>()),
    );
    expect(
      () => validateBinaryName('../new.bin'),
      throwsA(isA<FirmwareProblem>()),
    );
    expect(
      () => FirmwareManifest.read(bytes, ascii.encode('0')),
      throwsA(isA<FirmwareProblem>()),
    );
  });
}
