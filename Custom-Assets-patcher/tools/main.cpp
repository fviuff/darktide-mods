// Custom Assets patcher: installs the cooked assets in mods/<Mod>/Custom/<Folder>/ into Darktide's bundle folder.
// the plugin runs it when the game starts (with --startup <game pid>); it can also run on its own with the game closed

#include "common.h"
#include "install.h"

#include <cstdlib>
#include <fstream>
#include <iostream>
#include <sstream>
#include <string>

#define WIN32_LEAN_AND_MEAN
#define NOMINMAX
#include <windows.h>
#include <tlhelp32.h>

namespace {

using namespace ca;

struct Handle {
    explicit Handle(HANDLE value) : value(value) {}
    ~Handle() { if (value && value != INVALID_HANDLE_VALUE) CloseHandle(value); }
    Handle(const Handle &) = delete;
    Handle &operator=(const Handle &) = delete;
    HANDLE value;
};

fs::path executable_path() {
    std::wstring buffer(32768, L'\0');
    const DWORD length = GetModuleFileNameW(nullptr, buffer.data(), static_cast<DWORD>(buffer.size()));
    if (!length || length >= buffer.size()) throw PatcherError("could not find the patcher's own path");
    buffer.resize(length);
    return fs::path(buffer);
}

// a Darktide of this install running, other than the one that started us: its bundles are open then. two games
// starting together both see the other, so two patchers never write at once
bool game_is_running(const fs::path &game_root, DWORD startup_pid) {
    Handle snapshot(CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0));
    PROCESSENTRY32W entry{};
    entry.dwSize = sizeof(entry);
    if (snapshot.value == INVALID_HANDLE_VALUE || !Process32FirstW(snapshot.value, &entry))
        throw PatcherError("could not check whether Darktide.exe is running");
    const fs::path ours = game_root / "binaries" / "Darktide.exe";
    do {
        if (_wcsicmp(entry.szExeFile, L"Darktide.exe") != 0 || entry.th32ProcessID == startup_pid) continue;
        Handle process(OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, FALSE, entry.th32ProcessID));
        std::wstring image(32768, L'\0');
        DWORD length = static_cast<DWORD>(image.size());
        if (!process.value || !QueryFullProcessImageNameW(process.value, 0, image.data(), &length)) return true;   // cant tell: assume ours
        image.resize(length);
        std::error_code ec;
        if (fs::equivalent(image, ours, ec)) return true;
    } while (Process32NextW(snapshot.value, &entry));
    return false;
}

} // namespace

int main(int argc, char **argv) {
    DWORD startup_pid = 0;
    if (argc == 3 && std::string(argv[1]) == "--startup") startup_pid = std::strtoul(argv[2], nullptr, 10);

    // everything goes to the log, written at the end: a run that found nothing to do adds to it, so the warnings and
    // skipped folders of the last real install stay readable
    std::ostringstream log_text;
    std::streambuf *console = std::cout.rdbuf(log_text.rdbuf());
    int result = 1;
    bool up_to_date = false;
    fs::path log_path;
    try {
        const Layout layout = layout_for_executable(executable_path());
        log_path = layout.log;
        std::cout << "Custom Assets\n";
        if (game_is_running(layout.game_root, startup_pid)) throw PatcherError("Darktide is running. Close the game first.");
        result = install(layout, up_to_date);
    } catch (const std::exception &exc) {
        std::cout << "ERROR: " << error_text(exc) << "\n";
    }
    std::cout.rdbuf(console);
    if (log_path.empty()) return result;
    std::ofstream log_file(log_path, std::ios::binary | (up_to_date ? std::ios::app : std::ios::trunc));
    log_file << log_text.str();
    return result;
}
