#include "crash_dump.h"
#include <shellapi.h>

// A separate binary intentionally links no Flutter or application plugins.
int APIENTRY wWinMain(HINSTANCE, HINSTANCE, wchar_t*, int) {
  int argc = 0;
  wchar_t** argv = CommandLineToArgvW(GetCommandLineW(), &argc);
  const int result = argv ? CrashDump::RunHelper(argc, argv) : 2;
  if (argv) LocalFree(argv);
  return result < 0 ? 2 : result;
}
