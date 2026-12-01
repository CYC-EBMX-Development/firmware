import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:path/path.dart' as p;

import 'firmware.dart';

Future<T> withLocalFirmwareName<T>(
  File source,
  String filename,
  Future<T> Function(File) save,
) async {
  validateBinaryName(filename);
  if (filename == p.basename(source.path)) return save(source);

  final original = source.absolute.path;
  final destination = p.join(p.dirname(original), filename);
  if (await FileSystemEntity.type(original, followLinks: false) !=
      FileSystemEntityType.file) {
    throw const FirmwareProblem('原固件文件不存在或不是普通文件，无法重命名。');
  }
  _moveWithoutReplacing(original, destination);
  void restore(String problem) {
    try {
      _moveWithoutReplacing(destination, original);
    } on FirmwareProblem catch (error) {
      throw FirmwareProblem(
        '保存未发布固件失败：$problem\n无法恢复原文件名：${error.message}\n'
        '本地固件保留在：$destination',
      );
    }
  }

  try {
    return await save(File(destination));
  } on FirmwareProblem catch (error) {
    restore(error.message);
    rethrow;
  } on FileSystemException catch (error) {
    restore(error.message);
    rethrow;
  }
}

void _moveWithoutReplacing(String from, String to) {
  final (error, exists) = using((arena) {
    if (Platform.isWindows) {
      final source = _windowsPath(from).toNativeUtf16(allocator: arena);
      final destination = _windowsPath(to).toNativeUtf16(allocator: arena);
      final lastError = _lastError;
      final error = _moveFile(source, destination) != 0 ? 0 : lastError();
      return (error, error == 80 || error == 183);
    }
    if (Platform.isMacOS) {
      final source = from.toNativeUtf8(allocator: arena);
      final destination = to.toNativeUtf8(allocator: arena);
      const renameExcl = 0x00000004;
      final errno = _macErrno;
      final error = _renameMac(source, destination, renameExcl) == 0
          ? 0
          : errno().value;
      return (error, error == 17);
    }
    throw const FirmwareProblem('当前系统不支持重命名本地固件。');
  });
  if (exists) {
    throw FirmwareProblem('原目录已有「${p.basename(to)}」，不会覆盖。请换个文件名。');
  }
  if (error != 0) {
    throw FirmwareProblem('无法重命名本地固件（系统错误 $error）。请检查文件是否占用或目录是否可写。');
  }
}

String _windowsPath(String path) {
  if (path.startsWith(r'\\?\')) return path;
  if (path.startsWith(r'\\')) return '${r'\\?\UNC\'}${path.substring(2)}';
  return '${r'\\?\'}$path';
}

final _kernel32 = DynamicLibrary.open('kernel32.dll');
final _moveFile = _kernel32
    .lookupFunction<
      Int32 Function(Pointer<Utf16>, Pointer<Utf16>),
      int Function(Pointer<Utf16>, Pointer<Utf16>)
    >('MoveFileW', isLeaf: true);
final _lastError = _kernel32.lookupFunction<Uint32 Function(), int Function()>(
  'GetLastError',
  isLeaf: true,
);

final _renameMac = DynamicLibrary.process()
    .lookupFunction<
      Int32 Function(Pointer<Utf8>, Pointer<Utf8>, Uint32),
      int Function(Pointer<Utf8>, Pointer<Utf8>, int)
    >('renamex_np', isLeaf: true);
final _macErrno = DynamicLibrary.process()
    .lookupFunction<Pointer<Int32> Function(), Pointer<Int32> Function()>(
      '__error',
      isLeaf: true,
    );
