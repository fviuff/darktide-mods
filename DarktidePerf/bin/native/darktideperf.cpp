#define DARKTIDEPERF_DLL
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <tlhelp32.h>
#include <intrin.h>
#include <stdlib.h>
#include <string.h>
#include "darktideperf.h"
#include "MinHook.h"
#include "mimalloc.h"

namespace {

// Signatures

const uint8_t *g_text = nullptr;
size_t g_text_size = 0;

bool map_sections(const uint8_t *base) {
    auto nt = (const IMAGE_NT_HEADERS64 *)(base + ((const IMAGE_DOS_HEADER *)base)->e_lfanew);
    auto sec = IMAGE_FIRST_SECTION(nt);
    g_text = nullptr;
    for (int i = 0; i < nt->FileHeader.NumberOfSections; ++i)
        if (memcmp(sec[i].Name, ".text", 6) == 0) {
            g_text = base + sec[i].VirtualAddress;
            g_text_size = sec[i].Misc.VirtualSize;
        }
    return g_text != nullptr;
}

const uint8_t *find_pattern(const char *pattern) {
    uint8_t bytes[160];
    bool any[160];
    int n = 0;
    for (const char *p = pattern; *p && n < 160;) {
        if (*p == ' ') {
            ++p;
            continue;
        }
        any[n] = p[0] == '?';
        char hex[3] = {p[0], p[1], 0};
        bytes[n] = any[n] ? 0 : (uint8_t)strtoul(hex, nullptr, 16);
        ++n;
        p += 2;
    }
    const uint8_t *found = nullptr;
    for (size_t i = 0; i + n <= g_text_size; ++i) {
        if (g_text[i] != bytes[0]) continue;
        int k = 1;
        while (k < n && (any[k] || g_text[i + k] == bytes[k])) ++k;
        if (k == n) {
            if (found) return nullptr;
            found = g_text + i;
        }
    }
    return found;
}

const uint8_t *call_target(const uint8_t *call) { return call + 5 + *(const int32_t *)(call + 1); }

// Profiler begin
const char *const kScopeBegin =
    "48 89 5c 24 18 56 48 83 ec 40 65 48 8b 1c 25 58 00 00 00 be 58 00 00 00 48 8b 1b 83 3c 33 00 0f 85 ?? ?? ?? ?? "
    "33 c0 48 89 7c 24 50 38 05 ?? ?? ?? ?? c7 04 33 01 00 00 00 48 0f 44 c8 48 89 4c 24 20 48 8d 4c 24 58 ff 15 "
    "?? ?? ?? ?? 48 8b 44 24 58 48 89 44 24 28 33 c0 48 89 44 24 30 65 48 8b 04 25 58 00 00 00 bf 48 00 00 00";

// D3D12Instancer::thread_end, instance and small skinned batch counters
const char *const kThreadEndStats =
    "41 8b 47 20 8b 9c 24 08 01 00 00 83 c0 3f 41 8b 4f 10 83 e0 c0 44 03 f0 03 d9 48 8b 44 24 38 89 9c 24 08 01 00 "
    "00 80 78 09 00 74 2f 8b 05 ?? ?? ?? ?? f0 0f c1 8c 87 f0 00 00 00";
const int kThreadEndStatsAt = 0x2a;
// D3D12Instancer::thread_end, commands per thread counter
const char *const kThreadEndCommands =
    "49 83 c0 20 4d 3b c1 75 94 8b 05 ?? ?? ?? ?? f0 0f c1 9c 87 a0 00 00 00 48 8b bc 24 c8 00 00 00";
const int kThreadEndCommandsAt = 0x9;
// D3D12Instancer::insert_instance, skinned instance counter
const char *const kInsertSkinned =
    "8b 4d 18 ff c9 48 6b d1 70 48 8b 4d 20 48 8b 00 48 8b 54 0a 40 48 89 44 1a 04 b8 41 00 00 00 c6 45 01 01 48 8d "
    "15 ?? ?? ?? ?? 8b 0d ?? ?? ?? ?? f0 0f c1 84 8a ?? ?? ?? ?? 48 83 c6 10";
const int kInsertSkinnedAt = 0x23;
// D3D12Instancer::insert_instance, sanity check
const char *const kInsertSanity =
    "8b c2 48 6b d8 58 49 03 d8 48 3b 7b 38 75 0c 4c 3b 53 40 75 06 4c 3b 5b 48 74 2b 48 8d 05 ?? ?? ?? ?? b9 ?? ?? "
    "00 00";
const int kInsertSanityAt = 0x9;

// Futex emulation park, timed park, wake one and wake all
const char *const kPark =
    "48 89 5c 24 10 48 89 74 24 18 48 89 7c 24 20 41 56 48 83 ec 20 49 8b f0 8b da 4c 8b f1 e8 ?? ?? ?? ?? 48 8b c8 "
    "48 8b f8 ff 15 ?? ?? ?? ?? 85 c0 74 09 8b c8 ff 15 ?? ?? ?? ?? cc 41 8b 06 3b c3";
const int kParkTableCall = 0x1d;
const char *const kParkTimed =
    "48 89 5c 24 18 55 57 41 56 48 83 ec 30 49 8b d9 41 8b e8 4c 8b f1 e8 ?? ?? ?? ?? 48 8b c8 48 8b f8 ff 15 ?? ?? "
    "?? ?? 85 c0 74 09 8b c8 ff 15 ?? ?? ?? ?? cc 41 8b 06 48 89 74 24 50 4c 89 7c 24 58 85 c0 74 10";
const char *const kWakeOne =
    "48 89 5c 24 10 57 48 83 ec 20 48 8b f9 e8 ?? ?? ?? ?? 48 8b c8 48 8b d8 ff 15 ?? ?? ?? ?? 85 c0 74 09 8b c8 ff "
    "15 ?? ?? ?? ?? cc 4c 63 43 54";
const char *const kWakeAll =
    "48 89 6c 24 20 41 56 48 83 ec 20 4c 8b f1 e8 ?? ?? ?? ?? 48 8b c8 48 8b e8 ff 15 ?? ?? ?? ?? 85 c0 74 09 8b c8 "
    "ff 15 ?? ?? ?? ?? cc 48 89 74 24 38";

// GenericAllocator alloc, dealloc and allocated_size
const char *const kGenericAlloc =
    "48 89 5c 24 10 48 89 6c 24 18 48 89 74 24 20 57 41 54 41 55 41 56 41 57 48 83 ec 20 44 8b a1 88 00 00 00 45 8b "
    "f9 4d 8b f0 48 8b fa 48 8b d9";
const char *const kGenericDealloc =
    "40 56 57 48 83 ec 28 48 8b f2 48 8b f9 48 85 d2 75 09 33 c0 48 83 c4 28 5f 5e c3 48 89 5c 24 40 48 89 6c 24 48";
const char *const kGenericSize =
    "48 89 5c 24 08 48 89 6c 24 10 48 89 74 24 18 57 48 83 ec 20 8b b1 88 00 00 00 48 8d 99 8c 00 00 00 48 8b ea 48 "
    "8b f9 83 fe 01 75 0f 48 8d 15 ?? ?? ?? ?? 48 8b cb e8 ?? ?? ?? ??";
// The memory_globals allocators live until exit
const char *const kAllocatorNames[] = {"generic_allocator", "render_generic_allocator", "physx_generic_allocator",
                                       "resource_loader_generic_allocator"};

// Deprecated Lua binding wrapper
const char *const kDeprecated =
    "48 89 5c 24 08 48 89 74 24 10 57 48 83 ec 20 45 33 c0 ba ed d8 ff ff 48 8b f1 e8 ?? ?? ?? ?? ba ec d8 ff ff 48 "
    "8b ce 48 8b d8 e8 ?? ?? ?? ?? 48 8b 15 ?? ?? ?? ?? 4c 8b c3 b9 01 00 00 00 48 8b f8 e8 ?? ?? ?? ?? 48 8b ce 48 "
    "8b c7";
const int kDeprecatedToLString = 0x1a;
const int kDeprecatedToCFunction = 0x2a;

// Patches

struct Frozen {
    HANDLE handles[4096];
    int count = 0;
};

void freeze(Frozen &f) {
    f.count = 0;
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPTHREAD, 0);
    if (snap == INVALID_HANDLE_VALUE) return;
    DWORD pid = GetCurrentProcessId(), self = GetCurrentThreadId();
    THREADENTRY32 te;
    te.dwSize = sizeof te;
    for (BOOL ok = Thread32First(snap, &te); ok && f.count < 4096; ok = Thread32Next(snap, &te)) {
        if (te.th32OwnerProcessID != pid || te.th32ThreadID == self) continue;
        HANDLE h = OpenThread(THREAD_SUSPEND_RESUME | THREAD_GET_CONTEXT, FALSE, te.th32ThreadID);
        if (!h) continue;
        if (SuspendThread(h) == (DWORD)-1) {
            CloseHandle(h);
            continue;
        }
        // GetThreadContext waits until the suspend has happened
        CONTEXT c;
        c.ContextFlags = CONTEXT_CONTROL;
        GetThreadContext(h, &c);
        f.handles[f.count++] = h;
    }
    CloseHandle(snap);
}

void unfreeze(Frozen &f) {
    for (int i = 0; i < f.count; ++i) {
        ResumeThread(f.handles[i]);
        CloseHandle(f.handles[i]);
    }
    f.count = 0;
}

Frozen g_frozen;

bool write_code(uint8_t *at, const uint8_t *bytes, size_t n) {
    DWORD old;
    if (!VirtualProtect(at, n, PAGE_EXECUTE_READWRITE, &old)) return false;
    memcpy(at, bytes, n);
    VirtualProtect(at, n, old, &old);
    FlushInstructionCache(GetCurrentProcess(), at, n);
    return true;
}

struct Patch {
    uint8_t from[2];
    uint8_t to[2];
};
// The je, mov, lea and cmp each become a short jmp
const Patch kThreadEndStatsPatch = {{0x74, 0x2f}, {0xeb, 0x2f}};
const Patch kThreadEndCommandsPatch = {{0x8b, 0x05}, {0xeb, 0x0d}};
const Patch kInsertSkinnedPatch = {{0x48, 0x8d}, {0xeb, 0x14}};
const Patch kInsertSanityPatch = {{0x48, 0x3b}, {0xeb, 0x3b}};

// Detours

struct StallStack {
    uint32_t count;
    uint32_t capacity;
    int64_t *entries;
};

typedef void (*ScopeBegin)(const char *);
ScopeBegin g_begin_original = nullptr;

// All three pops expect an entry and skip their clock read for one without a name
void begin_detour(const char *name) {
    uint8_t *tls = *(uint8_t **)__readgsqword(0x58);
    StallStack *stack = *(StallStack **)(tls + 0x48);
    if (*(const int32_t *)(tls + 0x58) == 0 && stack && stack->count < stack->capacity) {
        int64_t *e = stack->entries + (size_t)stack->count * 3;
        e[0] = e[1] = e[2] = 0;
        ++stack->count;
        return;
    }
    g_begin_original(name);
}

typedef void (*WakeFn)(volatile int32_t *);
typedef uint8_t *(*WaitTableFn)(void);
WakeFn g_wake_one_original = nullptr;
WakeFn g_wake_all_original = nullptr;
WaitTableFn g_wait_table = nullptr;
// Threads parked in the old table before the switch only hear wakes through the old functions
volatile LONG g_waits_transition = 0;

void park_detour(volatile int32_t *addr, int32_t expected, const char *) {
    if (*addr == expected) WaitOnAddress(addr, &expected, sizeof expected, INFINITE);
}

uint64_t park_timed_detour(volatile int32_t *addr, void *, uint32_t ms, const char *) {
    if (*addr != 0) return 1;
    if (ms == 0) return 0;
    // Over 10 days counts as signalled like the engine
    const uint32_t kLongest = 864000000;
    int32_t zero = 0;
    DWORD error = GetLastError();
    BOOL woken = WaitOnAddress(addr, &zero, sizeof zero, ms > kLongest ? kLongest : ms);
    bool timed_out = !woken && GetLastError() == ERROR_TIMEOUT;
    SetLastError(error);
    return ms > kLongest || !timed_out;
}

void wake_one_detour(volatile int32_t *addr) {
    WakeByAddressSingle((PVOID)addr);
    if (g_waits_transition) g_wake_one_original(addr);
}

void wake_all_detour(volatile int32_t *addr) {
    WakeByAddressAll((PVOID)addr);
    if (g_waits_transition) g_wake_all_original(addr);
}

// Slot count at +0x54 and up to 64 slots in place at +0x58, low bit set once signalled
void flush_old_waiters() {
    uint8_t *table = g_wait_table();
    int32_t count = *(volatile int32_t *)(table + 0x54);
    if (count > 64) count = 64;
    for (int32_t i = 0; i < count; ++i) {
        uintptr_t slot = *(volatile uintptr_t *)(table + 0x58 + i * 8);
        if (slot && !(slot & 1)) g_wake_all_original((volatile int32_t *)slot);
    }
}

// Every engine caller re-checks its flag after a park returns, so an extra wake is harmless
DWORD WINAPI waits_watchdog(void *) {
    flush_old_waiters();
    for (int i = 0; i < 100; ++i) {
        Sleep(10);
        flush_old_waiters();
    }
    InterlockedExchange(&g_waits_transition, 0);
    // A thread that was already inside the old park and got preempted can still sit down in the old table
    for (;;) {
        Sleep(1000);
        flush_old_waiters();
    }
}

struct Block {
    void *p;
    uint64_t size;
};
typedef Block *(*AllocFn)(void *, Block *, uint64_t, uint32_t);
typedef uint64_t (*DeallocFn)(void *, void *);
typedef uint64_t (*SizeFn)(void *, void *);
AllocFn g_alloc_original = nullptr;
DeallocFn g_dealloc_original = nullptr;
SizeFn g_size_original = nullptr;
const char *g_routed[8] = {};
int g_routed_count = 0;

bool routed(void *self) {
    const char *name = *(const char *const *)((const uint8_t *)self + 0x10);
    for (int i = 0; i < g_routed_count; ++i)
        if (g_routed[i] == name) return true;
    return false;
}

Block *alloc_detour(void *self, Block *out, uint64_t size, uint32_t align) {
    if ((align & (align - 1)) == 0 && routed(self)) {
        // Size classes that are multiples of 16 bytes keep every block 16 aligned like the engine heaps
        void *p = align <= 16 ? mi_malloc(size < 16 ? 16 : (size + 15) & ~15ull) : mi_malloc_aligned(size, align);
        if (p) {
            out->p = p;
            out->size = mi_usable_size(p);
            return out;
        }
    }
    return g_alloc_original(self, out, size, align);
}

// Blocks from before the switch stay with the engine heaps
uint64_t dealloc_detour(void *self, void *p) {
    if (p && mi_is_in_heap_region(p)) {
        uint64_t size = mi_usable_size(p);
        mi_free(p);
        return size;
    }
    return g_dealloc_original(self, p);
}

uint64_t size_detour(void *self, void *p) {
    if (p && mi_is_in_heap_region(p)) return mi_usable_size(p);
    return g_size_original(self, p);
}

typedef int (*LuaCFunction)(void *);
typedef const char *(*ToLString)(void *, int, size_t *);
typedef LuaCFunction (*ToCFunction)(void *, int);
LuaCFunction g_deprecated_original = nullptr;
ToLString g_tolstring = nullptr;
ToCFunction g_tocfunction = nullptr;
const int kUpvalue1 = -10003;
const int kUpvalue2 = -10004;
const int kSeen = 4096;
volatile uint64_t g_seen[kSeen];

uint64_t message_hash(const char *s) {
    uint64_t h = 14695981039346656037ull;
    for (; s && *s; ++s) h = (h ^ (uint8_t)*s) * 1099511628211ull;
    return h ? h : 1;
}

// A full table keeps warning
bool first_sighting(uint64_t h) {
    for (int probe = 0; probe < kSeen; ++probe) {
        volatile uint64_t *slot = &g_seen[(h + probe) & (kSeen - 1)];
        uint64_t v = *slot;
        if (v == h) return false;
        if (v == 0) {
            uint64_t prior = (uint64_t)InterlockedCompareExchange64((volatile LONG64 *)slot, (LONG64)h, 0);
            if (prior == 0) return true;
            if (prior == h) return false;
        }
    }
    return true;
}

int deprecated_detour(void *L) {
    if (first_sighting(message_hash(g_tolstring(L, kUpvalue1, nullptr)))) return g_deprecated_original(L);
    return g_tocfunction(L, kUpvalue2)(L);
}

// Install

uint32_t g_applied = 0;
uint32_t g_attempted = 0;
bool g_minhook = false;
SRWLOCK g_lock = SRWLOCK_INIT;

// Trampolines go straight into the globals since a detour can run as soon as the group is live
bool hook_group(void *const *targets, void *const *detours, void **const *originals, int n) {
    for (int i = 0; i < n; ++i)
        if (MH_CreateHook(targets[i], detours[i], originals[i]) != MH_OK ||
            MH_QueueEnableHook(targets[i]) != MH_OK) {
            for (int k = 0; k <= i; ++k) MH_RemoveHook(targets[k]);
            return false;
        }
    // One thread freeze for the whole group
    if (MH_ApplyQueued() != MH_OK) {
        for (int k = 0; k < n; ++k) MH_RemoveHook(targets[k]);
        return false;
    }
    return true;
}

bool install_stall_warnings(const DtpTargets *t) {
    void *target = t->scope_begin;
    void *detour = (void *)&begin_detour;
    void **original = (void **)&g_begin_original;
    return hook_group(&target, &detour, &original, 1);
}

bool install_instancer(const DtpTargets *t) {
    uint8_t *at[] = {t->thread_end_stats, t->thread_end_commands, t->insert_skinned, t->insert_sanity};
    const Patch *patch[] = {&kThreadEndStatsPatch, &kThreadEndCommandsPatch, &kInsertSkinnedPatch, &kInsertSanityPatch};
    for (int i = 0; i < 4; ++i)
        if (memcmp(at[i], patch[i]->from, 2) != 0) return false;
    freeze(g_frozen);
    bool ok = true;
    for (int i = 0; i < 4 && ok; ++i) ok = write_code(at[i], patch[i]->to, 2);
    if (!ok)
        for (int i = 0; i < 4; ++i)
            if (memcmp(at[i], patch[i]->to, 2) == 0) write_code(at[i], patch[i]->from, 2);
    unfreeze(g_frozen);
    return ok;
}

bool install_waits(const DtpTargets *t) {
    void *targets[] = {t->park, t->park_timed, t->wake_one, t->wake_all};
    void *detours[] = {(void *)&park_detour, (void *)&park_timed_detour, (void *)&wake_one_detour,
                       (void *)&wake_all_detour};
    void **originals[] = {nullptr, nullptr, (void **)&g_wake_one_original, (void **)&g_wake_all_original};
    g_wait_table = (WaitTableFn)t->wait_table;
    g_waits_transition = 1;
    if (!hook_group(targets, detours, originals, 4)) {
        g_waits_transition = 0;
        return false;
    }
    HANDLE h = CreateThread(nullptr, 64 * 1024, &waits_watchdog, nullptr, STACK_SIZE_PARAM_IS_A_RESERVATION, nullptr);
    if (h) CloseHandle(h);
    return true;
}

bool install_allocator(const DtpTargets *t) {
    g_routed_count = 0;
    for (const char *name : t->allocator_names)
        if (name) g_routed[g_routed_count++] = name;
    if (!g_routed_count) return false;
    mi_free(mi_malloc(16));
    void *targets[] = {t->generic_alloc, t->generic_dealloc, t->generic_size};
    void *detours[] = {(void *)&alloc_detour, (void *)&dealloc_detour, (void *)&size_detour};
    void **originals[] = {(void **)&g_alloc_original, (void **)&g_dealloc_original, (void **)&g_size_original};
    return hook_group(targets, detours, originals, 3);
}

bool install_deprecation(const DtpTargets *t) {
    g_tolstring = (ToLString)t->lua_tolstring;
    g_tocfunction = (ToCFunction)t->lua_tocfunction;
    void *target = t->deprecated;
    void *detour = (void *)&deprecated_detour;
    void **original = (void **)&g_deprecated_original;
    return hook_group(&target, &detour, &original, 1);
}

void find_names(const uint8_t *base, DtpTargets *out) {
    auto nt = (const IMAGE_NT_HEADERS64 *)(base + ((const IMAGE_DOS_HEADER *)base)->e_lfanew);
    auto sec = IMAGE_FIRST_SECTION(nt);
    int n = 0;
    for (int s = 0; s < nt->FileHeader.NumberOfSections; ++s) {
        if (memcmp(sec[s].Name, ".rdata", 7) != 0) continue;
        const uint8_t *p = base + sec[s].VirtualAddress;
        size_t size = sec[s].Misc.VirtualSize;
        for (const char *name : kAllocatorNames) {
            size_t len = strlen(name) + 1;
            for (size_t i = 1; i + len <= size && n < 8; ++i)
                if (p[i - 1] == 0 && p[i] == (uint8_t)name[0] && memcmp(p + i, name, len) == 0)
                    out->allocator_names[n++] = (const char *)(p + i);
        }
    }
}

}

DTP_API uint32_t darktideperf_find(const uint8_t *base, DtpTargets *out) {
    memset(out, 0, sizeof *out);
    if (!map_sections(base)) return 0;
    uint32_t found = 0;
    out->scope_begin = (void *)find_pattern(kScopeBegin);
    if (out->scope_begin) found |= DTP_STALL_WARNINGS;

    const uint8_t *a = find_pattern(kThreadEndStats), *b = find_pattern(kThreadEndCommands),
                  *c = find_pattern(kInsertSkinned), *d = find_pattern(kInsertSanity);
    if (a && b && c && d) {
        out->thread_end_stats = (uint8_t *)a + kThreadEndStatsAt;
        out->thread_end_commands = (uint8_t *)b + kThreadEndCommandsAt;
        out->insert_skinned = (uint8_t *)c + kInsertSkinnedAt;
        out->insert_sanity = (uint8_t *)d + kInsertSanityAt;
        found |= DTP_INSTANCER;
    }

    const uint8_t *park = find_pattern(kPark);
    out->park = (void *)park;
    out->park_timed = (void *)find_pattern(kParkTimed);
    out->wake_one = (void *)find_pattern(kWakeOne);
    out->wake_all = (void *)find_pattern(kWakeAll);
    if (park) out->wait_table = (void *)call_target(park + kParkTableCall);
    if (out->park && out->park_timed && out->wake_one && out->wake_all) found |= DTP_WAITS;

    out->generic_alloc = (void *)find_pattern(kGenericAlloc);
    out->generic_dealloc = (void *)find_pattern(kGenericDealloc);
    out->generic_size = (void *)find_pattern(kGenericSize);
    find_names(base, out);
    if (out->generic_alloc && out->generic_dealloc && out->generic_size && out->allocator_names[0])
        found |= DTP_ALLOCATOR;

    const uint8_t *dep = find_pattern(kDeprecated);
    if (dep) {
        out->deprecated = (void *)dep;
        out->lua_tolstring = (void *)call_target(dep + kDeprecatedToLString);
        out->lua_tocfunction = (void *)call_target(dep + kDeprecatedToCFunction);
        found |= DTP_DEPRECATION;
    }
    return found;
}

DTP_API uint32_t darktideperf_install(const DtpTargets *t, uint32_t wanted) {
    AcquireSRWLockExclusive(&g_lock);
    wanted &= ~g_attempted;
    g_attempted |= wanted;
    // The engine jumps into this dll from now on, so it stays loaded until the game exits even when Lua frees it
    HMODULE self;
    if (wanted && !GetModuleHandleExW(GET_MODULE_HANDLE_EX_FLAG_FROM_ADDRESS | GET_MODULE_HANDLE_EX_FLAG_PIN,
                                      (LPCWSTR)&darktideperf_install, &self))
        wanted = 0;
    if (wanted & (DTP_STALL_WARNINGS | DTP_WAITS | DTP_ALLOCATOR | DTP_DEPRECATION) && !g_minhook) {
        MH_STATUS s = MH_Initialize();
        g_minhook = s == MH_OK || s == MH_ERROR_ALREADY_INITIALIZED;
        if (!g_minhook) wanted &= DTP_INSTANCER;
    }
    if (wanted & DTP_STALL_WARNINGS && t->scope_begin && install_stall_warnings(t)) g_applied |= DTP_STALL_WARNINGS;
    if (wanted & DTP_INSTANCER && t->thread_end_stats && install_instancer(t)) g_applied |= DTP_INSTANCER;
    if (wanted & DTP_WAITS && t->park && t->park_timed && t->wake_one && t->wake_all && t->wait_table &&
        install_waits(t))
        g_applied |= DTP_WAITS;
    if (wanted & DTP_ALLOCATOR && t->generic_alloc && t->generic_dealloc && t->generic_size && install_allocator(t))
        g_applied |= DTP_ALLOCATOR;
    if (wanted & DTP_DEPRECATION && t->deprecated && install_deprecation(t)) g_applied |= DTP_DEPRECATION;
    uint32_t applied = g_applied;
    ReleaseSRWLockExclusive(&g_lock);
    return applied;
}

DTP_API uint32_t darktideperf_apply(uint32_t wanted) {
    DtpTargets t;
    uint32_t found = darktideperf_find((const uint8_t *)GetModuleHandleW(nullptr), &t);
    return darktideperf_install(&t, wanted & found);
}

DTP_API int32_t darktideperf_waits_transition(void) { return g_waits_transition; }
