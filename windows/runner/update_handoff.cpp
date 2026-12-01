#include "update_handoff.h"

#include <windows.h>
#include <bcrypt.h>

#include <array>
#include <cstdint>
#include <filesystem>
#include <memory>
#include <regex>
#include <vector>

namespace {

namespace fs = std::filesystem;

struct HandleCloser {
  void operator()(HANDLE value) const {
    if (value && value != INVALID_HANDLE_VALUE) CloseHandle(value);
  }
};
using Handle = std::unique_ptr<void, HandleCloser>;

std::wstring WidePath(const std::string& input) {
  if (input.size() > 32767 || input.find('\0') != std::string::npos) return {};
  const auto size = static_cast<int>(input.size());
  const int count = MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
                                        input.data(), size, nullptr, 0);
  if (count == 0) return {};
  std::wstring result(count, L'\0');
  if (!MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, input.data(),
                           size, result.data(), count)) {
    return {};
  }
  return result;
}

bool IsOrdinaryDirectory(const fs::path& path) {
  const DWORD attributes = GetFileAttributesW(path.c_str());
  return attributes != INVALID_FILE_ATTRIBUTES &&
         (attributes & FILE_ATTRIBUTE_DIRECTORY) &&
         !(attributes & FILE_ATTRIBUTE_REPARSE_POINT);
}

bool IsStagedInstaller(const fs::path& installer) {
  std::wstring temp(32768, L'\0');
  const DWORD count = GetTempPathW(static_cast<DWORD>(temp.size()), temp.data());
  if (count == 0 || count >= temp.size()) return false;
  temp.resize(count);
  const auto root = fs::path(temp) / L"CYC-FirmwareTool-updates";
  const auto stage = installer.parent_path();
  static const std::wregex stage_name(L"download-[A-Za-z0-9-]+");
  static const std::wregex file_name(
      L"FirmwareTool-[0-9]+\\.[0-9]+\\.[0-9]+-windows-x64-Setup\\.exe");
  return installer.is_absolute() && installer == installer.lexically_normal() &&
         CompareStringOrdinal(root.c_str(), -1, stage.parent_path().c_str(),
                              -1, TRUE) == CSTR_EQUAL &&
         std::regex_match(stage.filename().native(), stage_name) &&
         std::regex_match(installer.filename().native(), file_name) &&
         IsOrdinaryDirectory(root) && IsOrdinaryDirectory(stage);
}

bool VerifyInstaller(HANDLE file, const std::string& expected) {
  if (expected.size() != 64) return false;
  BY_HANDLE_FILE_INFORMATION info{};
  if (!GetFileInformationByHandle(file, &info) ||
      (info.dwFileAttributes &
       (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
      info.nFileSizeHigh != 0 || info.nFileSizeLow == 0 ||
      info.nFileSizeLow >= 2147483648u) {
    return false;
  }
  BCRYPT_ALG_HANDLE algorithm = nullptr;
  if (BCryptOpenAlgorithmProvider(&algorithm, BCRYPT_SHA256_ALGORITHM, nullptr,
                                  0) < 0) {
    return false;
  }
  BCRYPT_HASH_HANDLE hash = nullptr;
  bool ok = BCryptCreateHash(algorithm, &hash, nullptr, 0, nullptr, 0, 0) >= 0;
  std::vector<unsigned char> buffer(64 * 1024);
  DWORD read = 0;
  while (ok) {
    ok = ReadFile(file, buffer.data(), static_cast<DWORD>(buffer.size()), &read,
                  nullptr) != FALSE;
    if (!ok || read == 0) break;
    ok = BCryptHashData(hash, buffer.data(), read, 0) >= 0;
  }
  std::array<unsigned char, 32> digest{};
  if (ok) {
    ok = BCryptFinishHash(hash, digest.data(),
                          static_cast<ULONG>(digest.size()), 0) >= 0;
  }
  if (hash) BCryptDestroyHash(hash);
  BCryptCloseAlgorithmProvider(algorithm, 0);
  if (!ok) return false;
  constexpr char hex[] = "0123456789abcdef";
  for (size_t i = 0; i < digest.size(); i++) {
    if (expected[2 * i] != hex[digest[i] >> 4] ||
        expected[2 * i + 1] != hex[digest[i] & 15]) {
      return false;
    }
  }
  return true;
}

bool MarkInternetDownload(const fs::path& installer) {
  const auto stream = installer.native() + L":Zone.Identifier";
  const Handle zone(CreateFileW(stream.c_str(), GENERIC_WRITE, FILE_SHARE_READ,
                                nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL,
                                nullptr));
  if (zone.get() == INVALID_HANDLE_VALUE) return false;
  constexpr char contents[] = "[ZoneTransfer]\r\nZoneId=3\r\n";
  constexpr DWORD length = sizeof(contents) - 1;
  DWORD written = 0;
  return WriteFile(zone.get(), contents, length, &written, nullptr) &&
         written == length;
}

bool LaunchHelper(const fs::path& launcher, const fs::path& installer,
                  HANDLE app, HANDLE locked_file) {
  auto handle_string = [](HANDLE handle) {
    return std::to_wstring(reinterpret_cast<uintptr_t>(handle));
  };
  std::wstring command = L"\"" + launcher.native() + L"\" " +
                         handle_string(app) + L" " +
                         handle_string(locked_file) + L" \"" +
                         installer.native() + L"\"";
  STARTUPINFOEXW startup{};
  startup.StartupInfo.cb = sizeof(startup);
  SIZE_T bytes = 0;
  InitializeProcThreadAttributeList(nullptr, 1, 0, &bytes);
  std::vector<unsigned char> storage(bytes);
  startup.lpAttributeList =
      reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
  if (!InitializeProcThreadAttributeList(startup.lpAttributeList, 1, 0,
                                         &bytes)) {
    return false;
  }
  HANDLE handles[] = {app, locked_file};
  PROCESS_INFORMATION process{};
  // Inherit only the wait handle and the open, write-protected installer.
  const bool launched =
      UpdateProcThreadAttribute(startup.lpAttributeList, 0,
                                PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles,
                                sizeof(handles), nullptr, nullptr) &&
      CreateProcessW(launcher.c_str(), command.data(), nullptr, nullptr, TRUE,
                     EXTENDED_STARTUPINFO_PRESENT, nullptr,
                     installer.parent_path().c_str(), &startup.StartupInfo,
                     &process);
  DeleteProcThreadAttributeList(startup.lpAttributeList);
  if (launched) {
    CloseHandle(process.hThread);
    CloseHandle(process.hProcess);
  }
  return launched;
}

}  // namespace

UpdateHandoff StartInstallerAfterExit(const std::string& path,
                                      const std::string& sha256) {
  const fs::path installer(WidePath(path));
  if (!IsStagedInstaller(installer)) return UpdateHandoff::kInvalidInstaller;
  SECURITY_ATTRIBUTES inherited{sizeof(SECURITY_ATTRIBUTES), nullptr, TRUE};
  const Handle file(CreateFileW(installer.c_str(), GENERIC_READ, FILE_SHARE_READ,
                                &inherited, OPEN_EXISTING,
                                FILE_FLAG_OPEN_REPARSE_POINT |
                                    FILE_FLAG_SEQUENTIAL_SCAN,
                                nullptr));
  if (file.get() == INVALID_HANDLE_VALUE ||
      !VerifyInstaller(file.get(), sha256)) {
    return UpdateHandoff::kInvalidInstaller;
  }
  if (!MarkInternetDownload(installer)) return UpdateHandoff::kLaunchFailed;

  std::wstring runner(32768, L'\0');
  const DWORD count = GetModuleFileNameW(nullptr, runner.data(),
                                         static_cast<DWORD>(runner.size()));
  if (count == 0 || count >= runner.size()) return UpdateHandoff::kLaunchFailed;
  runner.resize(count);
  constexpr wchar_t name[] = L"firmware_update_launcher.exe";
  const auto source = fs::path(runner).parent_path() / name;
  const auto launcher = installer.parent_path() / name;
  if (!CopyFileW(source.c_str(), launcher.c_str(), TRUE)) {
    return UpdateHandoff::kLaunchFailed;
  }
  HANDLE app = nullptr;
  const HANDLE current = GetCurrentProcess();
  const bool duplicated = DuplicateHandle(current, current, current, &app,
                                          SYNCHRONIZE, TRUE, 0) != FALSE;
  const Handle app_handle(app);
  if (!duplicated || !LaunchHelper(launcher, installer, app, file.get())) {
    DeleteFileW(launcher.c_str());
    return UpdateHandoff::kLaunchFailed;
  }
  return UpdateHandoff::kReady;
}
