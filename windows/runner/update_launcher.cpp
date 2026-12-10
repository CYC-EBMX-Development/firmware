#include <windows.h>
#include <shellapi.h>

#include <cstdint>
#include <cstdlib>
#include <cwchar>

namespace {

HANDLE ReadHandle(const wchar_t* argument) {
  wchar_t* end = nullptr;
  const auto value = std::wcstoull(argument, &end, 10);
  return *end == L'\0' ? reinterpret_cast<HANDLE>(static_cast<uintptr_t>(value))
                       : nullptr;
}

}  // namespace

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
  int count = 0;
  auto* arguments = CommandLineToArgvW(GetCommandLineW(), &count);
  if (!arguments || count != 4) {
    if (arguments) LocalFree(arguments);
    return EXIT_FAILURE;
  }
  const HANDLE app = ReadHandle(arguments[1]);
  const HANDLE installer = ReadHandle(arguments[2]);
  bool launched = false;
  if (app && installer && WaitForSingleObject(app, 60000) == WAIT_OBJECT_0) {
    if (SUCCEEDED(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED |
                                             COINIT_DISABLE_OLE1DDE))) {
      SHELLEXECUTEINFOW execute{};
      execute.cbSize = sizeof(execute);
      execute.fMask = SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC;
      execute.lpFile = arguments[3];
      execute.lpVerb = L"open";
      execute.nShow = SW_SHOWNORMAL;
      launched = ShellExecuteExW(&execute) != FALSE;
      CoUninitialize();
    }
  }
  if (app) CloseHandle(app);
  if (installer) CloseHandle(installer);
  LocalFree(arguments);
  if (!launched) {
    MessageBoxW(nullptr,
                L"\u65e0\u6cd5\u6253\u5f00\u5b89\u88c5\u5411\u5bfc\u3002"
                L"\u8bf7\u91cd\u65b0\u6253\u5f00\u5e94\u7528\uff0c"
                L"\u6216\u4ece GitHub \u624b\u52a8\u4e0b\u8f7d\u5b89\u88c5\u3002",
                L"CYC Firmware Manager", MB_OK | MB_ICONERROR);
  }
  return launched ? EXIT_SUCCESS : EXIT_FAILURE;
}
