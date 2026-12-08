// game plugin (binaries/plugins): runs tools/custom-assets-patcher.exe once when Darktide starts, before the game
// reads its bundles, so new or changed assets (and game updates) are patched without a separate step

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <cstdio>
#include <filesystem>
#include <string>

namespace fs = std::filesystem;
static INIT_ONCE patch_once = INIT_ONCE_STATIC_INIT;
// the patcher exits at once when nothing changed; a full install of many assets takes seconds, so five minutes
// means it hangs: the game then starts with the assets of the last install
static constexpr DWORD PATCHER_TIMEOUT_MS = 5 * 60 * 1000;

// added to the patcher's log when the patcher itself couldnt write it
static void log(const fs::path &tools, const char *message) {
    FILE *file = nullptr;
    _wfopen_s(&file, (tools / "custom-assets-patch.log").c_str(), L"ab");
    if (!file) return;
    fprintf(file, "%s\n", message);
    fclose(file);
}

static BOOL CALLBACK run_patcher(PINIT_ONCE, PVOID context, PVOID *) {
    const fs::path &tools = *static_cast<const fs::path *>(context);
    const fs::path exe = tools / "custom-assets-patcher.exe";
    std::wstring command = L"\"" + exe.native() + L"\" --startup " + std::to_wstring(GetCurrentProcessId());
    STARTUPINFOW info{};
    info.cb = sizeof(info);
    PROCESS_INFORMATION child{};
    if (!CreateProcessW(exe.c_str(), command.data(), nullptr, nullptr, FALSE, CREATE_NO_WINDOW, nullptr,
                        tools.parent_path().c_str(), &info, &child)) {
        log(tools, ("ERROR: the patcher could not be started (Windows error " + std::to_string(GetLastError()) + "); the game started with the last installed assets").c_str());
        return TRUE;
    }
    CloseHandle(child.hThread);
    if (WaitForSingleObject(child.hProcess, PATCHER_TIMEOUT_MS) == WAIT_TIMEOUT) {
        TerminateProcess(child.hProcess, 1);
        WaitForSingleObject(child.hProcess, 10000);
        log(tools, "ERROR: the patcher took longer than 5 minutes and was stopped; the game started with the last installed assets");
    }
    CloseHandle(child.hProcess);
    return TRUE;
}

extern "C" __declspec(dllexport) void *get_plugin_api(unsigned api_id) {
    if (api_id != 0) return nullptr;
    wchar_t host[32768];
    const DWORD size = GetModuleFileNameW(nullptr, host, static_cast<DWORD>(std::size(host)));
    if (!size || size >= std::size(host)) return nullptr;
    const fs::path host_path(std::wstring(host, size));
    if (_wcsicmp(host_path.filename().c_str(), L"Darktide.exe") != 0) return nullptr;
    fs::path tools = host_path.parent_path().parent_path() / "tools";
    InitOnceExecuteOnce(&patch_once, run_patcher, &tools, nullptr);
    return nullptr;
}
