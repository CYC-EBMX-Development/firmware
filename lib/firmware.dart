import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

enum FirmwareBranch {
  test,
  main;

  String get label => this == main ? 'main · 生产' : 'test · 测试';
}

class FirmwareProblem implements Exception {
  const FirmwareProblem(this.message);

  final String message;

  @override
  String toString() => message;
}

const manifestPath = 'cyc/firmware.json';
const checksumPath = 'cyc/firmware.md5';
const maxBinaryBytes = 100 * 1024 * 1024;

String firmwareChecksum(List<int> bytes) => md5.convert(bytes).toString();

bool validVersion(String version) {
  if (!RegExp(r'^20[0-9]{6}$').hasMatch(version)) return false;
  final year = int.parse(version.substring(0, 4));
  final month = int.parse(version.substring(4, 6));
  final day = int.parse(version.substring(6, 8));
  final date = DateTime.utc(year, month, day);
  return date.year == year && date.month == month && date.day == day;
}

String? versionFromFilename(String filename) {
  final candidates = {
    for (final match in RegExp(r'[0-9]+').allMatches(filename))
      if (match[0]!.length == 6 || match[0]!.length == 8)
        if (match[0]!.length == 6) '20${match[0]}' else match[0]!,
  }.where(validVersion).toSet();
  return candidates.length == 1 ? candidates.single : null;
}

void validateBinaryName(String name) {
  if (!RegExp(
        r'^[A-Za-z0-9][A-Za-z0-9_. -]*\.bin$',
        caseSensitive: false,
      ).hasMatch(name) ||
      name.length > 255 ||
      RegExp(
        r'^(CON|PRN|AUX|NUL|COM[1-9]|LPT[1-9]) *\.',
        caseSensitive: false,
      ).hasMatch(name)) {
    throw const FirmwareProblem('文件名不兼容：请使用字母、数字、空格、点、横线或下划线，并以 .bin 结尾。');
  }
}

enum EditKind { update, addVariant, addDevice }

typedef EntryKey = ({String device, String variant});

class FirmwareEntry {
  const FirmwareEntry(this.data);

  final Map<String, Object?> data;

  String get version => data['latest'] as String;
  String get filename => data['url'] as String;
}

class ReleaseDraft {
  const ReleaseDraft({
    required this.kind,
    required this.target,
    required this.filename,
    required this.binary,
    required this.version,
    required this.baseRevision,
    this.pendingCommit,
  });

  factory ReleaseDraft.fromJson(Object? value) {
    if (value case {
      'kind': final String kind,
      'device': final String device,
      'variant': final String variant,
      'filename': final String filename,
      'binary': final String binary,
      'version': final String version,
      'baseRevision': final String baseRevision,
      'pendingCommit': final String? pendingCommit,
    }) {
      return ReleaseDraft(
        kind: EditKind.values.byName(kind),
        target: (device: device, variant: variant),
        filename: filename,
        binary: base64Decode(binary),
        version: version,
        baseRevision: baseRevision,
        pendingCommit: pendingCommit,
      );
    }
    throw const FormatException('Invalid release draft');
  }

  final EditKind kind;
  final EntryKey target;
  final String filename;
  final Uint8List binary;
  final String version;
  final String baseRevision;
  final String? pendingCommit;

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'device': target.device,
    'variant': target.variant,
    'filename': filename,
    'binary': base64Encode(binary),
    'version': version,
    'baseRevision': baseRevision,
    'pendingCommit': pendingCommit,
  };

  ReleaseDraft revise({
    String? version,
    String? baseRevision,
    String? commit,
  }) => ReleaseDraft(
    kind: kind,
    target: target,
    filename: filename,
    binary: binary,
    version: version ?? this.version,
    baseRevision: baseRevision ?? this.baseRevision,
    pendingCommit: commit,
  );
}

class FirmwareManifest {
  FirmwareManifest._(this.devices, this._newline);

  factory FirmwareManifest.read(List<int> bytes, List<int> checksum) {
    try {
      if (firmwareChecksum(bytes) != ascii.decode(checksum).trim()) {
        throw const FirmwareProblem('固件清单与 firmware.md5 不匹配，已停止发布。');
      }
      final text = utf8.decode(bytes);
      final document = jsonDecode(text);
      if (document is! Map<String, Object?>) throw const FormatException();
      final devices = <String, Map<String, FirmwareEntry>>{};
      for (final MapEntry(key: device, value: variants) in document.entries) {
        if (variants is! Map<String, Object?>) throw const FormatException();
        devices[device] = {
          for (final MapEntry(key: variant, value: entry) in variants.entries)
            variant: switch (entry) {
              {'latest': final String version, 'url': String(), 'md5': String()}
                  when validVersion(version) =>
                FirmwareEntry(entry as Map<String, Object?>),
              _ => throw const FormatException(),
            },
        };
      }
      return FirmwareManifest._(devices, text.endsWith('\n'));
    } on FormatException {
      throw const FirmwareProblem('固件清单格式无效，无法读取设备或版本。');
    }
  }

  final Map<String, Map<String, FirmwareEntry>> devices;
  final bool _newline;

  FirmwareEntry? entry(EntryKey key) => devices[key.device]?[key.variant];

  ReleasePreview prepare({
    required FirmwareBranch branch,
    required String revision,
    required ReleaseDraft draft,
    required bool includeBinary,
  }) {
    final target = draft.target;
    if (target.device.trim().isEmpty || target.variant.trim().isEmpty) {
      throw const FirmwareProblem('设备名和变体名不能为空。');
    }
    final previous = entry(target);
    final deviceExists = devices.containsKey(target.device);
    final validTarget = switch (draft.kind) {
      EditKind.update => previous != null,
      EditKind.addVariant => deviceExists && previous == null,
      EditKind.addDevice => !deviceExists,
    };
    if (!validTarget) {
      throw const FirmwareProblem('设备或变体不存在，或已被其他人新增。请重新选择目标。');
    }
    if (!validVersion(draft.version)) {
      throw const FirmwareProblem('请选择有效的版本日期（YYYYMMDD）。');
    }
    final rollback =
        previous != null && draft.version.compareTo(previous.version) <= 0;
    if (rollback && branch == FirmwareBranch.main) {
      throw FirmwareProblem('main 的版本日期必须晚于 ${previous.version}。');
    }
    validateBinaryName(draft.filename);
    if (draft.binary.isEmpty || draft.binary.length > maxBinaryBytes) {
      throw const FirmwareProblem('固件必须为非空 .bin 文件，且不能超过 100 MiB。');
    }

    final document = {
      for (final device in devices.entries)
        device.key: {
          for (final variant in device.value.entries)
            variant.key: variant.value.data,
        },
    };
    final binaryChecksum = firmwareChecksum(draft.binary);
    final next = {
      ...?previous?.data,
      'latest': draft.version,
      'url': draft.filename,
      'md5': binaryChecksum,
    }..remove('updateInfoFile');
    (document[target.device] ??= {})[target.variant] = next;
    final contents = const JsonEncoder.withIndent('  ').convert(document);
    final manifest = utf8.encode(_newline ? '$contents\n' : contents);
    return ReleasePreview(
      branch: branch,
      revision: revision,
      draft: draft,
      previous: previous,
      rollback: rollback,
      binaryChecksum: binaryChecksum,
      files: {
        if (includeBinary) 'cyc/${draft.filename}': draft.binary,
        manifestPath: manifest,
        checksumPath: ascii.encode(firmwareChecksum(manifest)),
      },
    );
  }
}

class ReleasePreview {
  const ReleasePreview({
    required this.branch,
    required this.revision,
    required this.draft,
    required this.previous,
    required this.rollback,
    required this.binaryChecksum,
    required this.files,
  });

  final FirmwareBranch branch;
  final String revision;
  final ReleaseDraft draft;
  final FirmwareEntry? previous;
  final bool rollback;
  final String binaryChecksum;
  final Map<String, List<int>> files;

  String get suggestedMessage =>
      'chore(firmware): 更新 ${draft.target.device} / '
      '${draft.target.variant} 固件至 ${draft.version}';
}
