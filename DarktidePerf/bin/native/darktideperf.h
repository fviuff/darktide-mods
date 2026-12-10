#pragma once
#include <stdint.h>

#ifdef DARKTIDEPERF_DLL
#define DTP_API extern "C" __declspec(dllexport)
#else
#define DTP_API extern "C" __declspec(dllimport)
#endif

enum {
    DTP_STALL_WARNINGS = 1,
    DTP_INSTANCER = 2,
    DTP_WAITS = 4,
    DTP_ALLOCATOR = 8,
    DTP_DEPRECATION = 16,
};

typedef struct DtpTargets {
    void *scope_begin;
    // First byte of each instancer patch
    uint8_t *thread_end_stats;
    uint8_t *thread_end_commands;
    uint8_t *insert_skinned;
    uint8_t *insert_sanity;
    void *park;
    void *park_timed;
    void *wake_one;
    void *wake_all;
    void *wait_table;
    void *generic_alloc;
    void *generic_dealloc;
    void *generic_size;
    const char *allocator_names[8];
    void *deprecated;
    void *lua_tolstring;
    void *lua_tocfunction;
} DtpTargets;

DTP_API uint32_t darktideperf_apply(uint32_t wanted);

DTP_API uint32_t darktideperf_find(const uint8_t *base, DtpTargets *out);
DTP_API uint32_t darktideperf_install(const DtpTargets *targets, uint32_t wanted);
DTP_API int32_t darktideperf_waits_transition(void);
