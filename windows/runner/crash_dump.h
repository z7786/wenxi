#ifndef RUNNER_CRASH_DUMP_H_
#define RUNNER_CRASH_DUMP_H_
#include <windows.h>
#include <string>
#include <atomic>

// A small helper process waits without polling. It does not load Flutter.
class CrashDump {
 public:
  static CrashDump& Instance();
  bool Start(const std::wstring& path) noexcept;
  void Capture(EXCEPTION_POINTERS* info) noexcept;
  void Stop() noexcept;
  static int RunHelper(int argc, wchar_t** argv) noexcept;
  bool available() const noexcept;
 private:
  // Crash entry never waits on an application mutex. Stop waits for the bounded
  // capture to finish before unmapping its storage.
  std::atomic<int> gate_{2}; // 0 ready, 1 capturing, 2 stopped
  HANDLE mapping_ = nullptr, trigger_ = nullptr, done_ = nullptr;
  HANDLE process_ = nullptr;
  void* shared_ = nullptr;
  std::wstring pending_;
};
#endif
