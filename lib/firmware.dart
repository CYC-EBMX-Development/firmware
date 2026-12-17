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

enum EditKind {
  update,
  addVariant,
  addDevice,
  renameDevice,
  deleteDevice,
  deleteVariant;

  bool get deviceLevel => this == renameDevice || this == deleteDevice;
  bool get deletes => this == deleteDevice || this == deleteVariant;
  bool get structural => deviceLevel || deletes;
}

typedef EntryKey = ({String device, String? variant});

extension EntryKeyLabel on EntryKey {
  String get label => variant == null ? device : '$device / $variant';
}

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
  String? newName,
  bool cleanFirmware,
});

extension FirmwareChangeRecord on FirmwareChange {
  static FirmwareChange fromJson(Object? value) {
    if (value case {
      'kind': final String kind,
      'device': final String device,
      'variant': final String? variant,
      'filename': final String? filename,
      'binaryId': final String? binaryId,
      'version': final String version,
      'baseRevision': final String baseRevision,
      'pendingCommit': final String? pendingCommit,
    }) {
      final operation = EditKind.values.byName(kind);
      final newName = value['newName'];
      final cleanFirmware = value['cleanFirmware'];
      if ((newName != null && newName is! String) ||
          (cleanFirmware != null && cleanFirmware is! bool) ||
          operation.deviceLevel != (variant == null) ||
          (operation == EditKind.renameDevice && newName == null) ||
          (operation.deletes && newName != null) ||
          (!operation.deletes && cleanFirmware == true) ||
          (operation.structural && version.isNotEmpty) ||
          (filename == null
              ? binaryId != null ||
                    (!operation.structural && operation != EditKind.update)
              : operation.structural ||
                    binaryId == null ||
                    !RegExp(r'^[0-9a-f]{64}$').hasMatch(binaryId))) {
        throw const FormatException('Invalid firmware change');
      }
      return (
        kind: operation,
        target: (device: device, variant: variant),
        filename: filename,
        binaryId: binaryId,
        version: version,
        baseRevision: baseRevision,
        pendingCommit: pendingCommit,
        newName: newName as String?,
        cleanFirmware: cleanFirmware == true,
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
    if (newName != null) 'newName': newName,
    if (cleanFirmware) 'cleanFirmware': true,
  };

  EntryKey get destination => (
    device: kind == EditKind.renameDevice ? newName! : target.device,
    variant: kind == EditKind.renameDevice ? null : newName ?? target.variant,
  );

  bool conflictsWith(FirmwareChange other) {
    for (final first in [target, destination]) {
      for (final second in [other.target, other.destination]) {
        if (first.device == second.device &&
            (first.variant == second.variant ||
                first.variant == null ||
                second.variant == null ||
                kind == EditKind.addDevice ||
                other.kind == EditKind.addDevice)) {
          return true;
        }
      }
    }
    return false;
  }

  FirmwareChange revise({String? version, String? commit}) => (
    kind: kind,
    target: target,
    filename: filename,
    binaryId: binaryId,
    version: version ?? this.version,
    baseRevision: baseRevision,
    pendingCommit: commit,
    newName: newName,
    cleanFirmware: cleanFirmware,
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
    if (target.device.trim().isEmpty ||
        (target.variant?.trim().isEmpty ?? false) ||
        (change.newName?.trim().isEmpty ?? false) ||
        change.kind.deviceLevel != (target.variant == null)) {
      throw const FirmwareProblem('设备名和变体名不能为空。');
    }
    final previous = entry(target);
    final deviceExists = devices.containsKey(target.device);
    final validTarget = switch (change.kind) {
      EditKind.update => previous != null,
      EditKind.addVariant => deviceExists && previous == null,
      EditKind.addDevice => !deviceExists,
      EditKind.renameDevice || EditKind.deleteDevice => deviceExists,
      EditKind.deleteVariant => previous != null,
    };
    if (!validTarget) {
      throw const FirmwareProblem('设备或变体不存在，或已被其他人新增。请重新选择目标。');
    }
    if (change.newName != null) {
      final destination = change.destination;
      if (destination == target ||
          (change.kind.deviceLevel
              ? devices.containsKey(destination.device)
              : entry(destination) != null)) {
        throw const FirmwareProblem('新名称与现有设备或变体重复。');
      }
    }
    if (change.kind.structural) return (previous: previous, rollback: false);
    if (!validVersion(change.version)) {
      throw const FirmwareProblem('请选择有效的版本日期（YYYYMMDD）。');
    }
    final dateOrFileChanged =
        change.filename != null || change.version != previous?.version;
    if (!dateOrFileChanged && change.newName == null) {
      throw const FirmwareProblem('版本日期没有变化，无需上传。');
    }
    final rollback =
        previous != null &&
        dateOrFileChanged &&
        change.version.compareTo(previous.version) <= 0;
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
    final document = {
      for (final device in devices.entries)
        device.key: {
          for (final variant in device.value.entries)
            variant.key: variant.value.data,
        },
    };
    final target = change.target;
    final destination = change.destination;
    if (change.kind.structural) {
      final affectedEntries = <String, FirmwareEntry>{
        if (target.variant case final variant?)
          variant: previous!
        else
          ...devices[target.device]!,
      };
      if (change.kind.deviceLevel) {
        final variants = document.remove(target.device)!;
        if (!change.kind.deletes) document[destination.device] = variants;
      } else {
        document[target.device]!.remove(target.variant);
      }
      return ReleasePreview(
        branch: branch,
        revision: revision,
        change: change,
        filename: null,
        previous: previous,
        rollback: false,
        binaryChecksum: null,
        files: _manifestFiles(document),
        affectedEntries: affectedEntries,
      );
    }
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

    final binaryChecksum = binary == null
        ? previous!.data['md5'] as String
        : firmwareChecksum(binary);
    final next = {
      ...?previous?.data,
      'latest': change.version,
      if (binary != null) ...{'url': filename, 'md5': binaryChecksum},
    };
    if (binary != null) next.remove('updateInfoFile');
    if (destination != target) document[target.device]?.remove(target.variant);
    (document[destination.device] ??= {})[destination.variant!] = next;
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
        ..._manifestFiles(document),
      },
    );
  }

  Map<String, List<int>> _manifestFiles(Map<String, Object?> document) {
    final contents = const JsonEncoder.withIndent('  ').convert(document);
    final manifest = utf8.encode(_newline ? '$contents\n' : contents);
    return {
      manifestPath: manifest,
      checksumPath: ascii.encode(firmwareChecksum(manifest)),
    };
  }
}

class ReleasePreview {
  ReleasePreview({
    required this.branch,
    required this.revision,
    required this.change,
    required this.filename,
    required this.previous,
    required this.rollback,
    required this.binaryChecksum,
    required this.files,
    this.affectedEntries = const {},
  });

  final FirmwareBranch branch;
  final String revision;
  final FirmwareChange change;
  final String? filename;
  final FirmwareEntry? previous;
  final bool rollback;
  final String? binaryChecksum;
  final Map<String, List<int>> files;
  final Map<String, FirmwareEntry> affectedEntries;
  final Set<String> removedPaths = {};

  String get suggestedMessage =>
      'chore(firmware): ${switch (change.kind) {
        EditKind.deleteDevice || EditKind.deleteVariant => '删除 ${change.target.label}',
        _ when change.newName != null => '编辑 ${change.target.label} → ${change.destination.label}',
        _ => '更新 ${change.target.label} ${change.binaryId == null ? '版本日期为' : '固件至'} ${change.version}',
      }}';
}
