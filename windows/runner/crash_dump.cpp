#include "crash_dump.h"
#include <dbghelp.h>
#include <array>
#include <cstdint>
#include <vector>

namespace {
constexpr uint32_t kMagic = 0x41535443;
constexpr ULONG64 kMaxBytes = 16 * 1024 * 1024;
#ifdef _MSC_VER
#pragma warning(push)
// Windows CONTEXT requires alignment padding. Both processes use this native
// layout; packing it would misalign the exception context.
#pragma warning(disable : 4324)
#endif
struct CrashState {
  uint32_t magic;
  DWORD pid, thread;
  EXCEPTION_RECORD exception;
  CONTEXT context;
};
#ifdef _MSC_VER
#pragma warning(pop)
#endif
struct DumpOutput { HANDLE file; ULONGLONG started; };
BOOL CALLBACK BoundDump(void* context, PMINIDUMP_CALLBACK_INPUT input,
                        PMINIDUMP_CALLBACK_OUTPUT output) {
  auto* target = static_cast<DumpOutput*>(context);
  if (input->CallbackType == CancelCallback) {
    LARGE_INTEGER size{};
    output->CheckCancel = TRUE;
    output->Cancel = GetTickCount64() - target->started > 4000 ||
        (GetFileSizeEx(target->file, &size) && static_cast<ULONG64>(size.QuadPart) > kMaxBytes);
  }
  return TRUE;
}
HANDLE ParseHandle(const wchar_t* value) {
  wchar_t* end = nullptr;
  const auto number = _wcstoui64(value, &end, 10);
  return number && end && !*end ? reinterpret_cast<HANDLE>(number) : nullptr;
}
void Close(HANDLE& handle) {
  if (handle && handle != INVALID_HANDLE_VALUE) CloseHandle(handle);
  handle = nullptr;
}
}

CrashDump& CrashDump::Instance() {
  static auto* instance = new CrashDump();
  return *instance;
}

bool CrashDump::Start(const std::wstring& path) noexcept {
  Stop();
  HANDLE target = nullptr, file = INVALID_HANDLE_VALUE;
  LPPROC_THREAD_ATTRIBUTE_LIST attributes = nullptr;
  bool initialized_attributes = false;
  bool success = false;
  try {
    pending_ = path + L".pending";
    SECURITY_ATTRIBUTES security{sizeof(security), nullptr, TRUE};
    mapping_ = CreateFileMappingW(INVALID_HANDLE_VALUE, &security, PAGE_READWRITE,
                                 0, sizeof(CrashState), nullptr);
    trigger_ = CreateEventW(&security, TRUE, FALSE, nullptr);
    done_ = CreateEventW(&security, TRUE, FALSE, nullptr);
    target = OpenProcess(PROCESS_QUERY_INFORMATION | PROCESS_VM_READ | SYNCHRONIZE,
                         TRUE, GetCurrentProcessId());
    file = CreateFileW(pending_.c_str(), GENERIC_WRITE, FILE_SHARE_READ | FILE_SHARE_DELETE,
                      &security, CREATE_NEW, FILE_ATTRIBUTE_NORMAL, nullptr);
    shared_ = mapping_ ? MapViewOfFile(mapping_, FILE_MAP_ALL_ACCESS, 0, 0, sizeof(CrashState)) : nullptr;
    if (shared_ && trigger_ && done_ && target && file != INVALID_HANDLE_VALUE) {
      auto* state = static_cast<CrashState*>(shared_);
      *state = {};
      state->magic = kMagic;
      state->pid = GetCurrentProcessId();
      std::array<HANDLE, 5> handles{mapping_, trigger_, done_, target, file};
      SIZE_T bytes = 0;
      InitializeProcThreadAttributeList(nullptr, 1, 0, &bytes);
      std::vector<char> storage(bytes);
      attributes = reinterpret_cast<LPPROC_THREAD_ATTRIBUTE_LIST>(storage.data());
      initialized_attributes = InitializeProcThreadAttributeList(attributes, 1, 0, &bytes) != FALSE;
      if (initialized_attributes && UpdateProcThreadAttribute(attributes, 0,
          PROC_THREAD_ATTRIBUTE_HANDLE_LIST, handles.data(), sizeof(handles), nullptr, nullptr)) {
        wchar_t executable[32768]{};
        const auto length = GetModuleFileNameW(nullptr, executable, 32768);
        if (length && length < 32768) {
          std::wstring helper(executable);
          helper = helper.substr(0, helper.find_last_of(L"\\/") + 1) + L"asterlink_crash_helper.exe";
          std::wstring command = L"\"" + helper + L"\" --asterlink-crash-helper";
          for (const auto handle : handles) command += L" " + std::to_wstring(reinterpret_cast<uintptr_t>(handle));
          STARTUPINFOEXW startup{};
          startup.StartupInfo.cb = sizeof(startup);
          startup.lpAttributeList = attributes;
          PROCESS_INFORMATION child{};
          if (CreateProcessW(helper.c_str(), command.data(), nullptr, nullptr, TRUE,
              CREATE_NO_WINDOW | EXTENDED_STARTUPINFO_PRESENT, nullptr, nullptr,
              &startup.StartupInfo, &child)) {
            CloseHandle(child.hThread);
            process_ = child.hProcess;
            success = true;
          }
        }
      }
      if (initialized_attributes) DeleteProcThreadAttributeList(attributes);
      attributes = nullptr;
    }
  } catch (...) {}
  Close(target);
  Close(file);
  if (!success) Stop();
  else gate_.store(0);
  return success;
}

void CrashDump::Capture(EXCEPTION_POINTERS* info) noexcept {
  if (!info || !info->ExceptionRecord || !info->ContextRecord) return;
  int expected = 0;
  if (!gate_.compare_exchange_strong(expected, 1)) return;
  auto* state = static_cast<CrashState*>(shared_);
  state->thread = GetCurrentThreadId();
  state->exception = *info->ExceptionRecord;
  state->exception.ExceptionRecord = nullptr;
  state->context = *info->ContextRecord;
  if (SetEvent(trigger_)) WaitForSingleObject(done_, 5000);
  gate_.store(0);
}

void CrashDump::Stop() noexcept {
  int expected = 0;
  while (!gate_.compare_exchange_weak(expected, 2)) {
    if (expected == 2) break;
    expected = 0;
    Sleep(1);
  }
  if (trigger_) SetEvent(trigger_);  // Zero thread ID means a clean shutdown.
  if (process_ && WaitForSingleObject(process_, 1000) == WAIT_TIMEOUT) {
    // Only our dedicated helper is terminated; a stuck debugger API must not
    // leave an orphan holding a private dump open after opt-out/shutdown.
    TerminateProcess(process_, 1);
    WaitForSingleObject(process_, 1000);
  }
  Close(process_);
  if (shared_) UnmapViewOfFile(shared_);
  shared_ = nullptr;
  Close(mapping_); Close(trigger_); Close(done_);
  if (!pending_.empty()) DeleteFileW(pending_.c_str());
  pending_.clear();
}

bool CrashDump::available() const noexcept {
  return process_ && WaitForSingleObject(process_, 0) == WAIT_TIMEOUT;
}

int CrashDump::RunHelper(int argc, wchar_t** argv) noexcept {
  if (argc != 7 || wcscmp(argv[1], L"--asterlink-crash-helper") != 0) return -1;
  HANDLE handles[5]{};
  for (int i = 0; i < 5; ++i) if (!(handles[i] = ParseHandle(argv[i + 2]))) return 2;
  auto* state = static_cast<CrashState*>(MapViewOfFile(handles[0], FILE_MAP_READ, 0, 0, sizeof(CrashState)));
  if (!state || state->magic != kMagic || GetProcessId(handles[3]) != state->pid) return 2;
  HANDLE waits[] = {handles[1], handles[3]};
  bool ok = false;
  if (WaitForMultipleObjects(2, waits, FALSE, INFINITE) == WAIT_OBJECT_0 && state->thread) {
    EXCEPTION_POINTERS pointers{const_cast<EXCEPTION_RECORD*>(&state->exception), const_cast<CONTEXT*>(&state->context)};
    MINIDUMP_EXCEPTION_INFORMATION exception{state->thread, &pointers, FALSE};
    DumpOutput output{handles[4], GetTickCount64()};
    MINIDUMP_CALLBACK_INFORMATION callback{BoundDump, &output};
    ok = MiniDumpWriteDump(handles[3], state->pid, handles[4],
        static_cast<MINIDUMP_TYPE>(MiniDumpNormal | MiniDumpWithThreadInfo | MiniDumpFilterModulePaths),
        &exception, nullptr, &callback) != FALSE;
    LARGE_INTEGER size{};
    ok = ok && GetFileSizeEx(handles[4], &size) && size.QuadPart > 0 && static_cast<ULONG64>(size.QuadPart) <= kMaxBytes;
    if (ok) FlushFileBuffers(handles[4]);
  }
  wchar_t path[32768]{};
  const auto length = GetFinalPathNameByHandleW(handles[4], path, 32768, FILE_NAME_NORMALIZED);
  CloseHandle(handles[4]);
  if (length && length < 32768) {
    std::wstring pending(path);
    if (pending.size() > 8 && pending.substr(pending.size() - 8) == L".pending") {
      if (ok) ok = MoveFileExW(pending.c_str(), pending.substr(0, pending.size() - 8).c_str(), MOVEFILE_WRITE_THROUGH) != FALSE;
      if (!ok) DeleteFileW(pending.c_str());
    }
  }
  SetEvent(handles[2]);
  UnmapViewOfFile(state);
  for (int i = 0; i < 4; ++i) CloseHandle(handles[i]);
  return ok ? 0 : 1;
}
