#pragma once
#include <stdint.h>

#ifdef BLOODSTAINS_DLL
#define BLOODSTAINS_API extern "C" __declspec(dllexport)
#else
#define BLOODSTAINS_API extern "C" __declspec(dllimport)
#endif

struct BloodStainsEngine {
    // Where the handle lookup starts, -1 when that global is the table itself, else its offset in what the global points at
    uint8_t **handle_table;
    int32_t table_field;
    uint32_t generation_mask;
    uint32_t locals;
    uint32_t worlds;
    uint32_t dirty;
    uint32_t world;
    uint32_t nodes;
    void (*set_anim_moving)(void *world, void *unit, int reason);
};

BLOODSTAINS_API int bloodstains_start(void);
BLOODSTAINS_API int bloodstains_start_at(const uint8_t *base);
BLOODSTAINS_API const char *bloodstains_error(void);
BLOODSTAINS_API void bloodstains_engine(BloodStainsEngine *out);
BLOODSTAINS_API void bloodstains_use(const BloodStainsEngine *engine);

BLOODSTAINS_API void bloodstains_follow(const void *unit, float seconds);
BLOODSTAINS_API void bloodstains_watch(const void *const *units, int count);
BLOODSTAINS_API int bloodstains_recorded(const void *unit);
BLOODSTAINS_API double bloodstains_frame(double now, float *you);
BLOODSTAINS_API int bloodstains_keep(double from, double to, const float *radius, const void *killer, double killer_from, const float *killer_radius);
BLOODSTAINS_API int bloodstains_save(int kept, const char *path);
BLOODSTAINS_API void bloodstains_drop(int kept);
BLOODSTAINS_API void bloodstains_forget(void);
BLOODSTAINS_API void bloodstains_reset(void);

BLOODSTAINS_API int bloodstains_load(const char *path);
BLOODSTAINS_API int bloodstains_clip(int loaded, int which, float *out);
BLOODSTAINS_API int bloodstains_play(int loaded, int which, const void *unit, double start);
BLOODSTAINS_API void bloodstains_stop(int playing);
BLOODSTAINS_API void bloodstains_unload(int loaded);

BLOODSTAINS_API const char *bloodstains_folder(const char *name);
BLOODSTAINS_API int bloodstains_write(const char *path, const char *bytes, int length);
BLOODSTAINS_API int bloodstains_read(const char *path, const char **out);
BLOODSTAINS_API int bloodstains_remove(const char *path);
