import 'dart:convert';
import 'dart:typed_data';

import 'package:firmware_tool/firmware.dart';
import 'package:flutter_test/flutter_test.dart';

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

  ReleaseDraft draft(EditKind kind, EntryKey target, String version) =>
      ReleaseDraft(
        kind: kind,
        target: target,
        filename: 'new.bin',
        binary: Uint8List.fromList([0, 1, 2, 255]),
        version: version,
        baseRevision: 'base',
      );

  test('updates only the selected entry and computes both checksums', () {
    final preview = manifest.prepare(
      branch: FirmwareBranch.test,
      revision: 'base',
      draft: draft(EditKind.update, (
        device: 'Controller',
        variant: 'Normal',
      ), '20260618'),
      includeBinary: true,
    );
    expect(preview.rollback, isTrue);
    final binary = preview.files['cyc/new.bin']!;
    final data = preview.files[manifestPath]!;
    final checksum = preview.files[checksumPath]!;
    expect(ascii.decode(checksum), firmwareChecksum(data));
    final next = FirmwareManifest.read(data, checksum);
    final target = next.devices['Controller']!['Normal']!;
    expect(target.data, {
      'latest': '20260618',
      'url': 'new.bin',
      'md5': firmwareChecksum(binary),
      'other': 42,
    });
    expect(
      next.devices['Controller']!['Pro']!.data,
      manifest.devices['Controller']!['Pro']!.data,
    );
  });

  test('main rejects rollback but can add a device or variant', () {
    ReleasePreview prepare(ReleaseDraft draft) => manifest.prepare(
      branch: FirmwareBranch.main,
      revision: 'base',
      draft: draft,
      includeBinary: true,
    );
    expect(
      () => prepare(
        draft(EditKind.update, (
          device: 'Controller',
          variant: 'Normal',
        ), '20260618'),
      ),
      throwsA(isA<FirmwareProblem>()),
    );
    final preview = prepare(
      draft(EditKind.addVariant, (
        device: 'Controller',
        variant: 'Plus',
      ), '20260101'),
    );
    expect(preview.previous, isNull);
    expect(preview.rollback, isFalse);
    expect(
      prepare(
        draft(EditKind.addDevice, (
          device: 'New',
          variant: 'Normal',
        ), '20260101'),
      ).previous,
      isNull,
    );
    expect(
      () => prepare(
        draft(EditKind.addDevice, (
          device: 'Controller',
          variant: 'Plus',
        ), '20260101'),
      ),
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
