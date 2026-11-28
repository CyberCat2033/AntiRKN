import 'dart:ffi';

import 'package:ffi/ffi.dart';

const _fixedFileInfoSignature = 0xFEEF04BD;
const _fixedFileInfoBytes = 52;

/// `FILEVERSION major,minor,patch,build` as Flutter's Windows runner writes it
/// from `--build-name` and `--build-number` (Runner.rc). The high and low
/// halves are `dwFileVersionMS` and `dwFileVersionLS` of VS_FIXEDFILEINFO.
(String, int) windowsFileVersion(int high, int low) =>
    ('${high >> 16}.${high & 0xffff}.${low >> 16}', low & 0xffff);

/// Version and build number of a Windows executable from its VERSIONINFO
/// resource. Windows bundles carry no `version.json` asset (Flutter writes it
/// only for Linux and web), so this is where a Windows build learns its own
/// version. Null when the resource is missing or malformed. Windows only.
(String, int)? readWindowsFileVersion(String executable) {
  final library = DynamicLibrary.open('version.dll');
  final infoSize = library
      .lookupFunction<
        Uint32 Function(Pointer<Utf16>, Pointer<Uint32>),
        int Function(Pointer<Utf16>, Pointer<Uint32>)
      >('GetFileVersionInfoSizeW');
  final info = library
      .lookupFunction<
        Int32 Function(Pointer<Utf16>, Uint32, Uint32, Pointer<Void>),
        int Function(Pointer<Utf16>, int, int, Pointer<Void>)
      >('GetFileVersionInfoW');
  final query = library
      .lookupFunction<
        Int32 Function(
          Pointer<Void>,
          Pointer<Utf16>,
          Pointer<Pointer<Void>>,
          Pointer<Uint32>,
        ),
        int Function(
          Pointer<Void>,
          Pointer<Utf16>,
          Pointer<Pointer<Void>>,
          Pointer<Uint32>,
        )
      >('VerQueryValueW');
  return using((arena) {
    final path = executable.toNativeUtf16(allocator: arena);
    final size = infoSize(path, arena<Uint32>());
    if (size == 0 || size > 1 << 20) return null;
    final data = arena<Uint8>(size).cast<Void>();
    if (info(path, 0, size, data) == 0) return null;
    final fixed = arena<Pointer<Void>>();
    final length = arena<Uint32>();
    if (query(data, r'\'.toNativeUtf16(allocator: arena), fixed, length) == 0 ||
        length.value < _fixedFileInfoBytes) {
      return null;
    }
    final words = fixed.value.cast<Uint32>();
    if (words[0] != _fixedFileInfoSignature) return null;
    return windowsFileVersion(words[2], words[3]);
  });
}
