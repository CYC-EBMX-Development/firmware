import 'dart:convert';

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
String pendingBinaryId(List<int> bytes) => sha256.convert(bytes).toString();

String firmwareZipFilename(FirmwareBranch branch, DateTime localTime) {
  String twoDigits(int value) => value.toString().padLeft(2, '0');
  final date =
      '${localTime.year.toString().padLeft(4, '0')}'
      '${twoDigits(localTime.month)}${twoDigits(localTime.day)}';
  final time =
      '${twoDigits(localTime.hour)}${twoDigits(localTime.minute)}'
      '${twoDigits(localTime.second)}';
  return 'CYC-Firmware-${branch.name}-$date-$time.zip';
}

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

enum FirmwareUsage { inUse, unused, unknown }

class FirmwareBinary {
  const FirmwareBinary({
    required this.filename,
    required this.objectId,
    required this.references,
    required this.reservedByDraft,
    required this.ambiguousReference,
  });

  final String filename;
  final String objectId;
  final List<EntryKey> references;
  final bool reservedByDraft;
  final bool ambiguousReference;

  FirmwareUsage get usage => references.isNotEmpty
      ? FirmwareUsage.inUse
      : ambiguousReference
      ? FirmwareUsage.unknown
      : FirmwareUsage.unused;

  String? get deletionBlock => switch (usage) {
    FirmwareUsage.inUse => '清单引用，不可删除',
    FirmwareUsage.unknown => '引用无法确认，不可删除',
    FirmwareUsage.unused => reservedByDraft ? '草稿占用，不可删除' : null,
  };
}

class FirmwareEntry {
  const FirmwareEntry(this.data);

  final Map<String, Object?> data;

  String get version => data['latest'] as String;
  String get filename => data['url'] as String;
}

typedef FirmwareChange = ({
  EditKind kind,
  EntryKey target,
  String? filename,
  String? binaryId,
  String version,
  String baseRevision,
  String? pendingCommit,
});

extension FirmwareChangeRecord on FirmwareChange {
  static FirmwareChange fromJson(Object? value) {
    if (value
        case {
          'kind': final String kind,
          'device': final String device,
          'variant': final String variant,
          'filename': final String? filename,
          'binaryId': final String? binaryId,
          'version': final String version,
          'baseRevision': final String baseRevision,
          'pendingCommit': final String? pendingCommit,
        }
        when (filename == null && binaryId == null && kind == 'update') ||
            (filename != null &&
                binaryId != null &&
                RegExp(r'^[0-9a-f]{64}$').hasMatch(binaryId))) {
      return (
        kind: EditKind.values.byName(kind),
        target: (device: device, variant: variant),
        filename: filename,
        binaryId: binaryId,
        version: version,
        baseRevision: baseRevision,
        pendingCommit: pendingCommit,
      );
    }
    throw const FormatException('Invalid firmware change');
  }

  Map<String, Object?> toJson() => {
    'kind': kind.name,
    'device': target.device,
    'variant': target.variant,
    'filename': filename,
    'binaryId': binaryId,
    'version': version,
    'baseRevision': baseRevision,
    'pendingCommit': pendingCommit,
  };

  FirmwareChange revise({String? version, String? commit}) => (
    kind: kind,
    target: target,
    filename: filename,
    binaryId: binaryId,
    version: version ?? this.version,
    baseRevision: baseRevision,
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

  ({FirmwareEntry? previous, bool rollback}) validateChange({
    required FirmwareBranch branch,
    required FirmwareChange change,
  }) {
    final target = change.target;
    if (target.device.trim().isEmpty || target.variant.trim().isEmpty) {
      throw const FirmwareProblem('设备名和变体名不能为空。');
    }
    final previous = entry(target);
    final deviceExists = devices.containsKey(target.device);
    final validTarget = switch (change.kind) {
      EditKind.update => previous != null,
      EditKind.addVariant => deviceExists && previous == null,
      EditKind.addDevice => !deviceExists,
    };
    if (!validTarget) {
      throw const FirmwareProblem('设备或变体不存在，或已被其他人新增。请重新选择目标。');
    }
    if (!validVersion(change.version)) {
      throw const FirmwareProblem('请选择有效的版本日期（YYYYMMDD）。');
    }
    if (change.filename == null && change.version == previous?.version) {
      throw const FirmwareProblem('版本日期没有变化，无需上传。');
    }
    final rollback =
        previous != null && change.version.compareTo(previous.version) <= 0;
    if (rollback && branch == FirmwareBranch.main) {
      throw FirmwareProblem('main 的版本日期必须晚于 ${previous.version}。');
    }
    return (previous: previous, rollback: rollback);
  }

  ReleasePreview prepare({
    required FirmwareBranch branch,
    required String revision,
    required FirmwareChange change,
    required List<int>? binary,
    required bool includeBinary,
  }) {
    final (previous: previous, rollback: rollback) = validateChange(
      branch: branch,
      change: change,
    );
    if (binary == null
        ? change.filename != null || previous == null
        : change.filename == null) {
      throw const FirmwareProblem('待发布的固件文件缺失或与记录不一致。');
    }
    final filename = change.filename ?? previous!.filename;
    validateBinaryName(filename);
    if (binary != null && (binary.isEmpty || binary.length > maxBinaryBytes)) {
      throw const FirmwareProblem('固件必须为非空 .bin 文件，且不能超过 100 MiB。');
    }

    final document = {
      for (final device in devices.entries)
        device.key: {
          for (final variant in device.value.entries)
            variant.key: variant.value.data,
        },
    };
    final binaryChecksum = binary == null
        ? previous!.data['md5'] as String
        : firmwareChecksum(binary);
    final next = {
      ...?previous?.data,
      'latest': change.version,
      if (binary != null) ...{'url': filename, 'md5': binaryChecksum},
    };
    if (binary != null) next.remove('updateInfoFile');
    (document[change.target.device] ??= {})[change.target.variant] = next;
    final contents = const JsonEncoder.withIndent('  ').convert(document);
    final manifest = utf8.encode(_newline ? '$contents\n' : contents);
    return ReleasePreview(
      branch: branch,
      revision: revision,
      change: change,
      filename: filename,
      previous: previous,
      rollback: rollback,
      binaryChecksum: binaryChecksum,
      files: {
        if (binary != null && includeBinary) 'cyc/$filename': binary,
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
    required this.change,
    required this.filename,
    required this.previous,
    required this.rollback,
    required this.binaryChecksum,
    required this.files,
  });

  final FirmwareBranch branch;
  final String revision;
  final FirmwareChange change;
  final String filename;
  final FirmwareEntry? previous;
  final bool rollback;
  final String binaryChecksum;
  final Map<String, List<int>> files;

  String get suggestedMessage =>
      'chore(firmware): 更新 ${change.target.device} / ${change.target.variant} '
      '${change.binaryId == null ? '版本日期为' : '固件至'} ${change.version}';
}
