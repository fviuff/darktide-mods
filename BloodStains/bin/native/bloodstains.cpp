#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <emmintrin.h>
#include <math.h>
#include <string.h>
#include <atomic>
#include <string>
#include <thread>
#include <vector>
#include "third_party/hde/hde64.h"
#define BLOODSTAINS_DLL
#include "bloodstains.h"

#define EXPORT BLOODSTAINS_API

typedef uint8_t u8;
typedef int16_t i16;
typedef uint16_t u16;
typedef uint32_t u32;
typedef int32_t i32;
typedef uint64_t u64;
typedef int64_t i64;

static BloodStainsEngine engine;
static bool started;
static const char *error = "not started";

// Finding the engine

struct Image {
    const u8 *base;
    u32 text, text_end, rdata, rdata_end;
    const RUNTIME_FUNCTION *functions;
    u32 function_count;
};

static bool read_image(const u8 *base, Image *image) {
    if (base[0] != 'M' || base[1] != 'Z') return false;
    const u8 *pe = base + *(const u32 *)(base + 0x3c);
    if (pe[0] != 'P' || pe[1] != 'E') return false;
    u32 sections = *(const u16 *)(pe + 6), optional = *(const u16 *)(pe + 20);
    const u8 *header = pe + 24;
    *image = {};
    image->base = base;
    // Exception directory: start and end of every function
    image->functions = (const RUNTIME_FUNCTION *)(base + *(const u32 *)(header + 112 + 3 * 8));
    image->function_count = *(const u32 *)(header + 112 + 3 * 8 + 4) / sizeof(RUNTIME_FUNCTION);
    for (u32 i = 0; i < sections; ++i) {
        const u8 *section = header + optional + 40 * i;
        u32 va = *(const u32 *)(section + 12), size = *(const u32 *)(section + 8);
        if (!memcmp(section, ".text\0", 6)) {
            image->text = va;
            image->text_end = va + size;
        }
        if (!memcmp(section, ".rdata\0", 7)) {
            image->rdata = va;
            image->rdata_end = va + size;
        }
    }
    return image->text && image->rdata && image->function_count;
}

static u32 find_string(const Image &image, const char *text) {
    size_t n = strlen(text) + 1;
    const u8 *b = image.base;
    for (u32 at = image.rdata + 1; at + n <= image.rdata_end; ++at)
        if (b[at] == (u8)text[0] && b[at - 1] == 0 && !memcmp(b + at, text, n)) return at;
    return 0;
}

static u32 lea_refs(const Image &image, u32 target, u32 *out, u32 max) {
    const u8 *b = image.base;
    u32 count = 0;
    for (u32 at = image.text; at + 7 <= image.text_end && count < max; ++at)
        if ((b[at] == 0x48 || b[at] == 0x4c) && b[at + 1] == 0x8d && (b[at + 2] & 0xc7) == 0x05 &&
            (i64)at + 7 + *(const i32 *)(b + at + 3) == target)
            out[count++] = at;
    return count;
}

// A function can be split into regions whose unwind info chains back to the first, all of them count
static const RUNTIME_FUNCTION *chain_root(const Image &image, const RUNTIME_FUNCTION *f) {
    for (int depth = 0; f && depth < 8; ++depth) {
        const u8 *unwind = image.base + f->UnwindData;
        if (!((unwind[0] >> 3) & UNW_FLAG_CHAININFO)) break;
        f = (const RUNTIME_FUNCTION *)(unwind + 4 + 2 * ((unwind[2] + 1) & ~1u));
    }
    return f;
}

struct Function {
    u32 count;
    u32 begin[8], end[8];
};

static bool function_around(const Image &image, u32 rva, Function *fn) {
    u32 lo = 0, hi = image.function_count, found = ~0u;
    while (lo < hi) {
        u32 mid = (lo + hi) / 2;
        const RUNTIME_FUNCTION &m = image.functions[mid];
        if (rva < m.BeginAddress) hi = mid;
        else if (rva >= m.EndAddress) lo = mid + 1;
        else {
            found = mid;
            break;
        }
    }
    if (found == ~0u) return false;
    u32 root = chain_root(image, &image.functions[found])->BeginAddress;
    fn->count = 0;
    for (u32 i = 0; i < image.function_count && fn->count < 8; ++i) {
        const RUNTIME_FUNCTION &f = image.functions[i];
        if (f.BeginAddress > root + 0x10000) break;
        if (f.BeginAddress >= root && chain_root(image, &f)->BeginAddress == root) {
            fn->begin[fn->count] = f.BeginAddress;
            fn->end[fn->count++] = f.EndAddress;
        }
    }
    return fn->count != 0;
}

static bool function_named(const Image &image, const char *name, Function *fn) {
    u32 refs[4];
    u32 text = find_string(image, name);
    return text && lea_refs(image, text, refs, 4) && function_around(image, refs[0], fn);
}

enum { RCX = 1, RSP = 4, RIP = 16, NO_BASE = -1 };

struct Instruction {
    u32 at, length;
    u8 opcode;
    int bits;
    int reg;
    bool memory, indexed, relative;
    int base;
    i64 disp, jump;
    u32 imm;
};

static bool read_instruction(const u8 *code, u32 at, Instruction &x) {
    hde64s h;
    u32 length = hde64_disasm(code, &h);
    if (!length || (h.flags & F_ERROR)) return false;
    x = {};
    x.at = at;
    x.length = length;
    x.opcode = h.opcode;
    x.bits = h.rex_w ? 64 : h.p_66 ? 16 : 32;
    x.reg = h.flags & F_MODRM ? h.modrm_reg | h.rex_r << 3 : -1;
    x.memory = (h.flags & F_MODRM) && h.modrm_mod != 3;
    if (x.memory) {
        if (h.modrm_mod == 0 && h.modrm_rm == 5) x.base = RIP;
        else if (h.modrm_rm == 4) {
            x.indexed = (h.sib_index | h.rex_x << 3) != 4;
            x.base = h.modrm_mod == 0 && h.sib_base == 5 ? NO_BASE : h.sib_base | h.rex_b << 3;
        } else x.base = h.modrm_rm | h.rex_b << 3;
        x.disp = h.flags & F_DISP8 ? (int8_t)h.disp.disp8 : h.flags & F_DISP32 ? (i32)h.disp.disp32 : 0;
    }
    x.relative = (h.flags & F_RELATIVE) != 0;
    if (x.relative) x.jump = h.flags & F_IMM8 ? (int8_t)h.imm.imm8 : (i32)h.imm.imm32;
    else x.imm = h.flags & F_IMM8 ? (u32)(i32)(int8_t)h.imm.imm8 : h.flags & F_IMM32 ? h.imm.imm32 : 0;
    return true;
}

template <class Visit> static void decode(const Image &image, u32 from, u32 to, Visit visit) {
    Instruction x;
    for (u32 at = from; at < to && read_instruction(image.base + at, at, x); at += x.length)
        if (!visit(x)) break;
}

template <class Visit> static void decode(const Image &image, const Function &fn, Visit visit) {
    bool going = true;
    for (u32 r = 0; r < fn.count && going; ++r)
        decode(image, fn.begin[r], fn.end[r], [&](const Instruction &x) { return going = visit(x); });
}

static bool on_object(const Instruction &x) {
    return x.memory && x.base >= 0 && x.base != RSP && x.base != RIP && !x.indexed;
}

static u32 rip_target(const Instruction &x) {
    return (u32)((i64)x.at + x.length + x.disp);
}

enum { ADD = 0x03, OR_REGISTER = 0x09, AND_EAX = 0x25, MOVSXD = 0x63, OR_IMMEDIATE = 0x83, OR_IMMEDIATE32 = 0x81, MOV = 0x8b, LEA = 0x8d, JMP = 0xe9, JMP_SHORT = 0xeb };

// Index = handle & 0x1ffff, generation = handle >> 17 masked, entry = table + index * 16. The table is a global
// (add r, [rip + table]) or sits in what a global points at (mov r8, [rip + global], add r, [r8 + field])
struct HandleTable {
    u32 global = 0;
    i32 field = -1;
    u32 generation_mask = 0xffffffffu;
};

// Both pose functions end in add rax, [unit + block] after the handle lookup
static bool pose_block(const Image &image, const char *name, u32 *block, HandleTable *table) {
    Function fn;
    if (!function_named(image, name, &fn)) return false;
    *block = 0;
    u32 from_global[17] = {};
    decode(image, fn, [&](const Instruction &x) {
        bool is_and = x.opcode == AND_EAX || ((x.opcode == OR_IMMEDIATE || x.opcode == OR_IMMEDIATE32) && (x.reg & 7) == 4 && !x.memory);
        if (x.opcode == MOV && x.bits == 64 && x.memory && x.base == RIP && x.reg >= 0) {
            from_global[x.reg] = rip_target(x);
        } else if (is_and && table && !table->global && x.imm != 0x1ffff) {
            table->generation_mask = x.imm;
        } else if (x.opcode == ADD && x.bits == 64 && x.memory) {
            if (x.base == RIP && table && !table->global) table->global = rip_target(x);
            else if (on_object(x) && x.disp < 0x40 && from_global[x.base] && table && !table->global) {
                table->global = from_global[x.base];
                table->field = (i32)x.disp;
            } else if (on_object(x) && x.disp >= 0x40) *block = (u32)x.disp;
        }
        return true;
    });
    return *block != 0;
}

// Set_local ors the dirty bits through [unit + dirty] and tail calls set_anim_moving(world = [unit + world], unit, 5)
static bool from_set_local(const Image &image) {
    Function fn;
    if (!function_named(image, "stingray::plugin_api::unit::set_local", &fn)) return false;
    u32 loaded[16] = {}, world = 0, call = 0;
    decode(image, fn, [&](const Instruction &x) {
        bool is_or = x.opcode == OR_REGISTER || ((x.opcode == OR_IMMEDIATE || x.opcode == OR_IMMEDIATE32) && (x.reg & 7) == 1);
        if (x.opcode == MOV && x.bits == 64 && on_object(x)) {
            loaded[x.reg] = (u32)x.disp;
            if (x.reg == RCX) world = (u32)x.disp;
        } else if (is_or && on_object(x) && x.disp == 0 && loaded[x.base]) {
            engine.dirty = loaded[x.base];
        } else if ((x.opcode == JMP || x.opcode == JMP_SHORT) && x.relative) {
            u32 target = (u32)((i64)x.at + x.length + x.jump);
            bool inside = false;
            for (u32 r = 0; r < fn.count; ++r) inside |= target >= fn.begin[r] && target < fn.end[r];
            if (!inside) {
                call = target;
                engine.world = world;
                return false;
            }
        }
        return true;
    });
    if (!call || !engine.dirty || !engine.world) return false;
    engine.set_anim_moving = (void (*)(void *, void *, int))(image.base + call);
    return true;
}

static bool from_node_count(const Image &image) {
    Function fn;
    if (!function_named(image, "stingray::plugin_api::unit::num_scene_graph_items", &fn)) return false;
    decode(image, fn, [&](const Instruction &x) {
        if (x.opcode == MOVSXD && on_object(x)) {
            engine.nodes = (u32)x.disp;
            return false;
        }
        return true;
    });
    return engine.nodes != 0;
}

EXPORT int bloodstains_start_at(const uint8_t *base) {
    Image image;
    HandleTable table;
    started = false;
    engine = {};
    if (!read_image(base, &image)) error = "the game exe has no readable layout";
    else if (!pose_block(image, "stingray::plugin_api::unit::local_pose", &engine.locals, &table) || !table.global)
        error = "local poses not found";
    else if (!pose_block(image, "stingray::plugin_api::unit::world_pose", &engine.worlds, nullptr)) error = "world poses not found";
    else if (!from_set_local(image)) error = "set_local not found";
    else if (!from_node_count(image)) error = "node count not found";
    else if ((engine.locals | engine.worlds | engine.dirty | engine.world | engine.nodes) >= 0x1000)
        error = "an engine offset doesnt look right";
    else {
        engine.handle_table = (u8 **)(base + table.global);
        engine.table_field = table.field;
        engine.generation_mask = table.generation_mask;
        started = true;
        error = "";
    }
    return started;
}

EXPORT int bloodstains_start(void) {
    return bloodstains_start_at((const u8 *)GetModuleHandleW(nullptr));
}

EXPORT const char *bloodstains_error(void) {
    return error;
}

EXPORT void bloodstains_engine(BloodStainsEngine *out) {
    *out = engine;
}

EXPORT void bloodstains_use(const BloodStainsEngine *e) {
    engine = *e;
    started = true;
    error = "";
}

// Units

static u8 *unit_of(u32 handle) {
    u32 index = handle & 0x1ffff;
    if (!handle || index == 0x1ffff) return nullptr;
    const u8 *table = *engine.handle_table;
    if (engine.table_field >= 0) table = table ? *(u8 *const *)(table + engine.table_field) : nullptr;
    if (!table) return nullptr;
    const u8 *entry = table + (u64)index * 16;
    if (*(const u32 *)entry != ((handle >> 17) & engine.generation_mask)) return nullptr;
    return *(u8 *const *)(entry + 8);
}

// A lua unit is a light userdata holding handle x 4 + 1
static u32 handle_of(const void *unit) {
    return (u32)((uintptr_t)unit >> 2);
}

template <class T> static T field(const u8 *object, u32 offset) {
    return *(const T *)(object + offset);
}

static void matrix_to_quat(const float *m, float *q) {
    float trace = m[0] + m[4] + m[8];
    if (trace > 0) {
        float s = sqrtf(trace + 1) * 2;
        q[3] = s / 4;
        q[0] = (m[5] - m[7]) / s;
        q[1] = (m[6] - m[2]) / s;
        q[2] = (m[1] - m[3]) / s;
    } else if (m[0] > m[4] && m[0] > m[8]) {
        float s = sqrtf(1 + m[0] - m[4] - m[8]) * 2;
        q[3] = (m[5] - m[7]) / s;
        q[0] = s / 4;
        q[1] = (m[3] + m[1]) / s;
        q[2] = (m[6] + m[2]) / s;
    } else if (m[4] > m[8]) {
        float s = sqrtf(1 + m[4] - m[0] - m[8]) * 2;
        q[3] = (m[6] - m[2]) / s;
        q[0] = (m[3] + m[1]) / s;
        q[1] = s / 4;
        q[2] = (m[7] + m[5]) / s;
    } else {
        float s = sqrtf(1 + m[8] - m[0] - m[4]) * 2;
        q[3] = (m[1] - m[3]) / s;
        q[0] = (m[6] + m[2]) / s;
        q[1] = (m[7] + m[5]) / s;
        q[2] = s / 4;
    }
    float length = sqrtf(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    for (int c = 0; c < 4; ++c) q[c] /= length;
}

static void quat_to_matrix(const float *q, float *m) {
    float x = q[0], y = q[1], z = q[2], w = q[3];
    m[0] = 1 - 2 * (y * y + z * z);
    m[1] = 2 * (x * y + z * w);
    m[2] = 2 * (x * z - y * w);
    m[3] = 2 * (x * y - z * w);
    m[4] = 1 - 2 * (x * x + z * z);
    m[5] = 2 * (y * z + x * w);
    m[6] = 2 * (x * z + y * w);
    m[7] = 2 * (y * z - x * w);
    m[8] = 1 - 2 * (x * x + y * y);
}

static i16 pack(float v) {
    float scaled = v * 32767;
    return (i16)(scaled < 0 ? scaled - 0.5f : scaled + 0.5f);
}

static void nlerp(const float *a, const float *b, float w, float *q) {
    float u = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3] < 0 ? -w : w, length = 0;
    for (int c = 0; c < 4; ++c) {
        q[c] = a[c] * (1 - w) + b[c] * u;
        length += q[c] * q[c];
    }
    length = sqrtf(length);
    for (int c = 0; c < 4; ++c) q[c] /= length;
}

// Ring buffers

static const double STEP = 1.0 / 30;
static const double ENEMY_SECONDS = 1.5;
// Out of range this long and the ring is freed, a dead enemy keeps it a bit longer in case it was the killer
static const double OUT_OF_RANGE = 2;
static const double DEAD_KEEP = 3;
static const int MAX_ENEMIES = 12;

// One row per frame, with only the bones that rotated or moved since the ring started. Most of a skeleton never does
struct Ring {
    u32 handle = 0;
    u32 nodes = 0;
    float distance = 0;
    u32 capacity = 0;
    u32 written = 0;
    double due = 0;
    double seen = 0;
    bool gone = false;
    u32 used = 0, stride = 0;
    std::vector<double> times;
    std::vector<float> first;
    std::vector<i16> rotation, translation;
    std::vector<u8> rows;
};

static Ring you;
static Ring enemies[MAX_ENEMIES];
static double last_now;

static void start_ring(Ring &r, u32 handle, u32 nodes, double seconds) {
    r.handle = handle;
    r.nodes = nodes;
    r.capacity = (u32)ceil(seconds / STEP) + 2;
    r.written = 0;
    r.gone = false;
    r.used = r.stride = 0;
    r.times.resize(r.capacity);
    r.first.resize((size_t)nodes * 16);
    r.rotation.assign(nodes, -1);
    r.translation.assign(nodes, -1);
    r.rows.clear();
}

static double ring_time(const Ring &r, u32 n) {
    return r.times[n % r.capacity];
}

// Every row so far gets what the bone was before it moved
static i16 add_to_rows(Ring &r, const void *before, u32 size) {
    if (r.used + size > r.stride) {
        u32 stride = r.stride + 256;
        std::vector<u8> rows((size_t)r.capacity * stride);
        for (u32 n = 0; n < r.capacity && r.used; ++n) memcpy(&rows[(size_t)n * stride], &r.rows[(size_t)n * r.stride], r.used);
        r.rows.swap(rows);
        r.stride = stride;
    }
    for (u32 n = 0; n < r.capacity; ++n) memcpy(&r.rows[(size_t)n * r.stride + r.used], before, size);
    r.used += size;
    return (i16)(r.used - size);
}

static __m128i pack_rotation(const float *local) {
    const __m128 scale = _mm_set1_ps(32767);
    return _mm_packs_epi32(_mm_cvtps_epi32(_mm_mul_ps(_mm_loadu_ps(local), scale)), _mm_cvtps_epi32(_mm_mul_ps(_mm_loadu_ps(local + 4), scale)));
}

static int differs(const float *a, const float *b, float by) {
    __m128 off = _mm_andnot_ps(_mm_set1_ps(-0.0f), _mm_sub_ps(_mm_loadu_ps(a), _mm_loadu_ps(b)));
    return _mm_movemask_ps(_mm_cmpgt_ps(off, _mm_set1_ps(by)));
}

static void record(Ring &r, const u8 *unit, double now) {
    const float *local = field<const float *>(unit, engine.locals);
    if (!r.written) {
        memcpy(r.first.data(), local, r.first.size() * 4);
        // Root translation is always stored, even if it never moves
        r.translation[0] = add_to_rows(r, &r.first[9], 12);
        r.due = now;
    } else if (now < r.due) {
        return;
    }
    r.due = r.due + STEP > now ? r.due + STEP : now + STEP;
    u32 slot = r.written % r.capacity;
    for (u32 k = 0; k < r.nodes; ++k, local += 16) {
        // Bones that havent moved yet are checked every 4th sample, noticing a few samples late is fine
        if (r.rotation[k] < 0 && r.translation[k] < 0 && ((k + r.written) & 3)) continue;
        const float *first = &r.first[(size_t)k * 16];
        if (r.rotation[k] < 0 && (differs(local, first, 1e-4f) | differs(local + 4, first + 4, 1e-4f))) {
            i16 before[8];
            _mm_storeu_si128((__m128i *)before, pack_rotation(first));
            r.rotation[k] = add_to_rows(r, before, 16);
        }
        if (r.translation[k] < 0 && (differs(local + 8, first + 8, 1e-3f) & 14)) r.translation[k] = add_to_rows(r, first + 9, 12);
        u8 *row = r.rows.data() + (size_t)slot * r.stride;
        if (r.rotation[k] >= 0) _mm_storeu_si128((__m128i *)(row + r.rotation[k]), pack_rotation(local));
        if (r.translation[k] >= 0) memcpy(row + r.translation[k], local + 9, 12);
    }
    r.times[slot] = now;
    ++r.written;
}

// Two axes are enough, the third is their cross
static void rotation_at(const Ring &r, u32 slot, u32 k, float *q) {
    float m[9];
    if (r.rotation[k] < 0) memcpy(m, &r.first[(size_t)k * 16], 36);
    else {
        const i16 *packed = (const i16 *)&r.rows[(size_t)slot * r.stride + r.rotation[k]];
        for (int c = 0; c < 6; ++c) m[c] = packed[c] / 32767.0f;
        m[6] = m[1] * m[5] - m[2] * m[4];
        m[7] = m[2] * m[3] - m[0] * m[5];
        m[8] = m[0] * m[4] - m[1] * m[3];
    }
    matrix_to_quat(m, q);
}

static const float *translation_at(const Ring &r, u32 slot, u32 k) {
    return (const float *)&r.rows[(size_t)slot * r.stride + r.translation[k]];
}

static Ring *enemy_with(u32 handle) {
    for (Ring &r : enemies)
        if (r.handle == handle) return &r;
    return nullptr;
}

// A full list takes the closer one, whoever is in your face is the likely killer
static Ring *free_ring(float distance) {
    Ring *farthest = nullptr;
    for (Ring &r : enemies) {
        if (!r.handle) return &r;
        if (!r.gone && r.distance > distance && (!farthest || r.distance > farthest->distance)) farthest = &r;
    }
    return farthest;
}

EXPORT void bloodstains_follow(const void *lua_unit, float seconds) {
    u32 handle = handle_of(lua_unit);
    const u8 *unit = started ? unit_of(handle) : nullptr;
    if (!unit) {
        you.handle = 0;
        return;
    }
    if (handle == you.handle && (u32)ceil(seconds / STEP) + 2 == you.capacity) return;
    start_ring(you, handle, (u32)field<i32>(unit, engine.nodes), seconds);
}

EXPORT void bloodstains_watch(const void *const *lua_units, int count) {
    const u8 *player = started ? unit_of(you.handle) : nullptr;
    if (!player) return;
    const float *at = field<const float *>(player, engine.worlds) + 12;
    for (int i = 0; i < count; ++i) {
        u32 handle = handle_of(lua_units[i]);
        const u8 *unit = unit_of(handle);
        if (!unit) continue;
        const float *p = field<const float *>(unit, engine.worlds) + 12;
        float distance = sqrtf((p[0] - at[0]) * (p[0] - at[0]) + (p[1] - at[1]) * (p[1] - at[1]) + (p[2] - at[2]) * (p[2] - at[2]));
        Ring *r = enemy_with(handle);
        if (!r) {
            r = free_ring(distance);
            if (!r) continue;
            start_ring(*r, handle, (u32)field<i32>(unit, engine.nodes), ENEMY_SECONDS);
        }
        r->distance = distance;
        r->seen = last_now;
    }
}

EXPORT int bloodstains_recorded(const void *lua_unit) {
    return enemy_with(handle_of(lua_unit)) != nullptr;
}

// Deaths

struct Window {
    Ring ring;
    std::vector<float> radius;
    double from = 0, to = 0;
};

struct Kept {
    Window you, killer;
};

static std::vector<Kept> kept;

static bool copy_window(const Ring &r, double from, double to, const float *radius, Window &w) {
    if (r.written < 2) return false;
    w = { r, std::vector<float>(radius, radius + r.nodes), from, to };
    return true;
}

EXPORT int bloodstains_keep(double from, double to, const float *radius, const void *killer, double killer_from, const float *killer_radius) {
    if (!started) return -1;
    // Record the exact moment of death too, not just the last 30 Hz sample
    const u8 *unit = unit_of(you.handle);
    if (unit && you.written && ring_time(you, you.written - 1) < last_now) {
        you.due = last_now;
        record(you, unit, last_now);
    }
    Kept k;
    if (!copy_window(you, from, to, radius, k.you)) return -1;
    const Ring *r = killer ? enemy_with(handle_of(killer)) : nullptr;
    if (r) copy_window(*r, killer_from, to, killer_radius, k.killer);
    kept.push_back(std::move(k));
    return (int)kept.size() - 1;
}

EXPORT void bloodstains_drop(int index) {
    if (index >= 0 && index < (int)kept.size()) kept[index] = Kept();
}

EXPORT void bloodstains_forget(void) {
    kept.clear();
}

// Clips

// Target joint position error in meters, a bones rotation error is this divided by its radius
static const float TOLERANCE = 0.0014f;
// Below a half so a coefficient that barely counts becomes 0
static const float ROUNDING = 0.33f;
static const float POSITION_UNIT = 1.0f / 4096;
static const int MAX_FRAMES = 511;
// The three smaller quaternion components are at most 1/sqrt(2), times this they fit in 13 bits
static const float QUAT_SCALE = 5790;

struct Probability {
    u16 fast = 32768, slow = 32768;
};

// Binary arithmetic coder, encode and decode share the same model code
struct Coder {
    std::vector<u8> *out;
    const u8 *in, *end;
    u32 low = 0, high = ~0u, code = 0;

    explicit Coder(std::vector<u8> *to) : out(to), in(nullptr), end(nullptr) {}

    Coder(const u8 *from, size_t size) : out(nullptr), in(from), end(from + size) {
        for (int i = 0; i < 4; ++i) code = code << 8 | next();
    }

    u32 next() {
        return in < end ? *in++ : 0;
    }

    int bit(int value, Probability &prob) {
        u32 p = ((u32)prob.fast + prob.slow) / 2;
        p = p < 64 ? 64 : p > 65472 ? 65472 : p;
        u32 middle = low + (u32)(((u64)(high - low) * p) >> 16);
        if (!out) value = code <= middle;
        if (value) {
            high = middle;
            prob.fast += (65535 - prob.fast) >> 4;
            prob.slow += (65535 - prob.slow) >> 6;
        } else {
            low = middle + 1;
            prob.fast -= prob.fast >> 4;
            prob.slow -= prob.slow >> 6;
        }
        while (!((low ^ high) >> 24)) {
            if (out) out->push_back((u8)(high >> 24));
            else code = code << 8 | next();
            low <<= 8;
            high = high << 8 | 255;
        }
        return value;
    }

    u32 raw(int bits, u32 value = 0) {
        u32 read = 0;
        for (int i = bits - 1; i >= 0; --i) {
            Probability even;
            read = read << 1 | (u32)bit(value >> i & 1, even);
        }
        return read;
    }

    void finish() {
        for (int i = 0; i < 4; ++i, low <<= 8) out->push_back((u8)(low >> 24));
    }
};

static int bit_length(u32 v) {
    int n = 0;
    for (; v; v >>= 1) ++n;
    return n;
}

struct Model {
    Probability kept, rotation, translation;
    Probability length[512];
    Probability size[4][12][6];

    // Context is the two previous coefficients and the neighbours in the previous channel
    void channel(Coder &c, std::vector<int> &q, const std::vector<int> *beside) {
        int count = (int)q.size(), used = count;
        while (used && !q[used - 1]) --used;
        u32 at = 1;
        for (int i = 8; i >= 0; --i) at = at << 1 | (u32)c.bit(used >> i & 1, length[at]);
        used = (int)(at & 511);
        u32 last = 0, before = 0;
        for (int i = 0; i < used; ++i) {
            u32 near_by = 2 * last + before, context = 5;
            if (near_by > 11) near_by = 11;
            if (beside) {
                u32 b = 2 * abs((*beside)[i]) + (i + 1 < count ? abs((*beside)[i + 1]) : 0) + (i ? abs((*beside)[i - 1]) : 0);
                context = bit_length(b < 15 ? b : 15);
            }
            u32 m = (u32)abs(q[i]), n = 0;
            while (n < 14 && c.bit(m > n, size[n < 3 ? n : 3][n < 2 ? near_by : near_by / 3][context])) ++n;
            if (n == 14) {
                int more = c.out ? bit_length(m - 13) - 1 : 0, read = 0;
                while (c.raw(1, read < more)) ++read;
                n = 13 + (1u << read | c.raw(read, m - 13));
            }
            q[i] = n && c.raw(1, q[i] < 0) ? -(int)n : (int)n;
            before = last;
            last = n;
        }
    }
};

static std::vector<float> cosines(u32 frames) {
    std::vector<float> out((size_t)frames * frames), circle(4 * frames);
    for (u32 n = 0; n < circle.size(); ++n) circle[n] = (float)(sqrt(2.0 / frames) * cos(3.14159265358979 * n / (2 * frames)));
    for (u32 f = 0; f < frames; ++f) {
        out[f] = circle[0] * 0.70710678f;
        for (u32 k = 1, at = 2 * f + 1; k < frames; ++k, at = (at + 2 * f + 1) % (4 * frames)) out[(size_t)k * frames + f] = circle[at];
    }
    return out;
}

static void to_coefficients(const std::vector<float> &table, const float *x, float unit, std::vector<int> &q) {
    size_t frames = q.size();
    for (size_t k = 0; k < frames; ++k) {
        const float *row = &table[k * frames];
        float sum = 0;
        for (size_t f = 0; f < frames; ++f) sum += row[f] * x[f];
        q[k] = (int)(sum / unit + (sum < 0 ? -ROUNDING : ROUNDING));
    }
}

static void from_coefficients(const std::vector<float> &table, const std::vector<int> &q, float unit, float *x) {
    size_t frames = q.size();
    memset(x, 0, frames * sizeof(float));
    for (size_t k = 0; k < frames; ++k) {
        if (!q[k]) continue;
        const float *row = &table[k * frames];
        float v = q[k] * unit;
        for (size_t f = 0; f < frames; ++f) x[f] += row[f] * v;
    }
}

static float radius_of(u32 step) {
    return 0.02f * powf(2, step / 8.0f);
}

static void multiply(const float *a, const float *b, float *q) {
    q[0] = a[3] * b[0] + a[0] * b[3] + a[1] * b[2] - a[2] * b[1];
    q[1] = a[3] * b[1] - a[0] * b[2] + a[1] * b[3] + a[2] * b[0];
    q[2] = a[3] * b[2] + a[0] * b[1] - a[1] * b[0] + a[2] * b[3];
    q[3] = a[3] * b[3] - a[0] * b[0] - a[1] * b[1] - a[2] * b[2];
}

static void normalize(float *q) {
    float length = sqrtf(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
    for (int c = 0; c < 4; ++c) q[c] /= length;
}

// Smallest three, the largest component is rebuilt from the others
static void code_quat(Coder &c, float *q) {
    int big = 0;
    for (int n = 1; n < 4; ++n)
        if (fabsf(q[n]) > fabsf(q[big])) big = n;
    float sign = q[big] < 0 ? -1.0f : 1.0f, sum = 0;
    big = (int)c.raw(2, big);
    for (int n = 0; n < 4; ++n) {
        if (n == big) continue;
        q[n] = ((float)c.raw(13, (u32)lroundf(q[n] * sign * QUAT_SCALE) + 4096) - 4096) / QUAT_SCALE;
        sum += q[n] * q[n];
    }
    q[big] = sqrtf(sum < 1 ? 1 - sum : 0);
}

static bool any(const std::vector<int> *q, int channels) {
    for (int n = 0; n < channels; ++n)
        for (int v : q[n])
            if (v) return true;
    return false;
}

static void write_clip(const Window &w, std::vector<u8> &out) {
    const Ring &r = w.ring;
    u32 oldest = r.written > r.capacity ? r.written - r.capacity : 0;
    double from = w.from > ring_time(r, oldest) ? w.from : ring_time(r, oldest);
    u32 frames = (u32)((w.to - from) / STEP + 1e-3) + 1;
    frames = frames < 2 ? 2 : frames > MAX_FRAMES ? MAX_FRAMES : frames;
    std::vector<u32> slot(frames), after(frames);
    std::vector<float> blend(frames);
    for (u32 f = 0, n = oldest; f < frames; ++f) {
        double t = w.to - (frames - 1 - f) * STEP;
        while (n + 2 < r.written && ring_time(r, n + 1) <= t) ++n;
        float b = (float)((t - ring_time(r, n)) / (ring_time(r, n + 1) - ring_time(r, n)));
        slot[f] = n % r.capacity;
        after[f] = (n + 1) % r.capacity;
        blend[f] = b < 0 ? 0 : b > 1 ? 1 : b;
    }

    size_t size_at = out.size();
    out.resize(size_at + 4);
    Coder c(&out);
    Model *model = new Model;
    std::vector<float> table = cosines(frames), q((size_t)frames * 4), x(frames);
    std::vector<int> channels[7];
    for (std::vector<int> &channel : channels) channel.resize(frames);
    c.raw(16, r.nodes);
    c.raw(9, frames);
    float quant = TOLERANCE * sqrtf((float)frames);
    for (u32 k = 0; k < r.nodes; ++k) {
        if (!c.bit(w.radius[k] > 0, model->kept)) continue;
        float mean[4] = {};
        bool rotates = r.rotation[k] >= 0, translates = r.translation[k] >= 0;
        if (rotates) {
            for (u32 f = 0; f < frames; ++f) {
                float a[4], b[4], *at = &q[(size_t)f * 4];
                rotation_at(r, slot[f], k, a);
                rotation_at(r, after[f], k, b);
                nlerp(a, b, blend[f], at);
                if (f && at[0] * at[-4] + at[1] * at[-3] + at[2] * at[-2] + at[3] * at[-1] < 0)
                    for (int n = 0; n < 4; ++n) at[n] = -at[n];
                for (int n = 0; n < 4; ++n) mean[n] += at[n];
            }
            normalize(mean);
        } else {
            rotation_at(r, 0, k, mean);
        }
        float whole[4] = { mean[0], mean[1], mean[2], mean[3] };
        code_quat(c, mean);
        // The decoded mean can come back with the opposite sign
        float side = whole[0] * mean[0] + whole[1] * mean[1] + whole[2] * mean[2] + whole[3] * mean[3] < 0 ? -1.0f : 1.0f;
        float step = roundf(8 * log2f(w.radius[k] / 0.02f));
        u32 radius = step < 0 ? 0 : step > 63 ? 63 : (u32)step;
        if (rotates) {
            float back[4] = { -mean[0], -mean[1], -mean[2], mean[3] };
            for (u32 f = 0; f < frames; ++f) {
                float relative[4];
                multiply(back, &q[(size_t)f * 4], relative);
                for (int n = 0; n < 4; ++n) q[(size_t)f * 4 + n] = relative[n] * side - (n == 3);
            }
            for (int n = 0; n < 4; ++n) {
                for (u32 f = 0; f < frames; ++f) x[f] = q[(size_t)f * 4 + n];
                to_coefficients(table, x.data(), quant / radius_of(radius), channels[n]);
            }
            rotates = any(channels, 4);
        }
        if (c.bit(rotates, model->rotation)) {
            c.raw(6, radius);
            for (int n = 0; n < 4; ++n) model->channel(c, channels[n], n ? &channels[n - 1] : nullptr);
        }
        float base[3];
        for (int n = 0; translates && n < 3; ++n) {
            for (u32 f = 0; f < frames; ++f) {
                float a = translation_at(r, slot[f], k)[n], b = translation_at(r, after[f], k)[n];
                x[f] = a + (b - a) * blend[f];
            }
            base[n] = roundf(x[0] / POSITION_UNIT);
            for (u32 f = 0; f < frames; ++f) x[f] -= base[n] * POSITION_UNIT;
            to_coefficients(table, x.data(), quant, channels[4 + n]);
        }
        // Still sent when nothing moves in the window, the bone can sit away from its rest position
        if (c.bit(translates, model->translation))
            for (int n = 0; n < 3; ++n) {
                c.raw(24, (u32)((i32)base[n] + (1 << 23)));
                model->channel(c, channels[4 + n], n ? &channels[3 + n] : nullptr);
            }
    }
    c.finish();
    delete model;
    u32 size = (u32)(out.size() - size_at - 4);
    memcpy(&out[size_at], &size, 4);
}

struct Clip {
    u32 size;
    u32 count;
    u32 frames;
    float step;
    u32 frame_size;
};

struct Rest {
    float p[3];
    float q[4];
};

enum { ROTATES = 1, MOVES = 2, KEPT = 4 };

static void read_clip(const u8 *bytes, size_t size, std::vector<u8> &out) {
    Coder c(bytes, size);
    Model *model = new Model;
    u32 nodes = c.raw(16), frames = c.raw(9), frame_size = 0;
    std::vector<float> table = cosines(frames), x((size_t)frames * 4);
    std::vector<int> channels[4];
    for (std::vector<int> &channel : channels) channel.resize(frames);
    std::vector<Rest> rest(nodes);
    std::vector<u8> flags(nodes);
    std::vector<std::vector<i16>> rotations(nodes);
    std::vector<std::vector<float>> translations(nodes);
    float quant = TOLERANCE * sqrtf((float)frames);
    for (u32 k = 0; k < nodes; ++k) {
        if (!c.bit(0, model->kept)) continue;
        flags[k] = KEPT;
        float *mean = rest[k].q;
        code_quat(c, mean);
        if (c.bit(0, model->rotation)) {
            flags[k] |= ROTATES;
            frame_size += 8;
            float unit = quant / radius_of(c.raw(6));
            for (int n = 0; n < 4; ++n) {
                std::fill(channels[n].begin(), channels[n].end(), 0);
                model->channel(c, channels[n], n ? &channels[n - 1] : nullptr);
                from_coefficients(table, channels[n], unit, &x[(size_t)n * frames]);
            }
            rotations[k].resize((size_t)frames * 4);
            for (u32 f = 0; f < frames; ++f) {
                float delta[4] = { x[f], x[frames + f], x[2 * frames + f], x[3 * frames + f] + 1 }, q[4];
                multiply(mean, delta, q);
                normalize(q);
                for (int n = 0; n < 4; ++n) rotations[k][(size_t)f * 4 + n] = pack(q[n]);
            }
        }
        if (c.bit(0, model->translation)) {
            flags[k] |= MOVES;
            frame_size += 12;
            translations[k].resize((size_t)frames * 3);
            for (int n = 0; n < 3; ++n) {
                float base = ((i32)c.raw(24) - (1 << 23)) * POSITION_UNIT;
                std::fill(channels[n].begin(), channels[n].end(), 0);
                model->channel(c, channels[n], n ? &channels[n - 1] : nullptr);
                from_coefficients(table, channels[n], quant, x.data());
                for (u32 f = 0; f < frames; ++f) translations[k][(size_t)f * 3 + n] = base + x[f];
            }
            memcpy(rest[k].p, translations[k].data(), 12);
        }
    }
    delete model;
    u32 flags_size = (nodes + 3) & ~3u;
    out.assign(sizeof(Clip) + nodes * sizeof(Rest) + flags_size + (size_t)frames * frame_size, 0);
    *(Clip *)out.data() = { (u32)out.size(), nodes, frames, (float)STEP, frame_size };
    u8 *at = out.data() + sizeof(Clip);
    memcpy(at, rest.data(), nodes * sizeof(Rest));
    memcpy(at += nodes * sizeof(Rest), flags.data(), nodes);
    at += flags_size;
    for (u32 f = 0; f < frames; ++f)
        for (u32 k = 0; k < nodes; ++k) {
            if (flags[k] & ROTATES) memcpy(at, &rotations[k][(size_t)f * 4], 8), at += 8;
            if (flags[k] & MOVES) memcpy(at, &translations[k][(size_t)f * 3], 12), at += 12;
        }
}

// Files

// Wide paths so a user name outside the codepage still works
static std::wstring wide(const char *utf8) {
    int n = MultiByteToWideChar(CP_UTF8, 0, utf8, -1, nullptr, 0);
    std::wstring out(n > 0 ? n - 1 : 0, L'\0');
    if (n > 1) MultiByteToWideChar(CP_UTF8, 0, utf8, -1, &out[0], n);
    return out;
}

static bool write_file(const char *path, const void *bytes, size_t length) {
    std::wstring target = wide(path), temp = target + L".tmp";
    HANDLE file = CreateFileW(temp.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    DWORD written = 0;
    BOOL ok = WriteFile(file, bytes, (DWORD)length, &written, nullptr) && written == length;
    CloseHandle(file);
    // Written next to it first, closing the game mid write keeps the old file
    ok = ok && MoveFileExW(temp.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING);
    if (!ok) DeleteFileW(temp.c_str());
    return ok;
}

static bool read_file(const char *path, std::vector<u8> &out) {
    HANDLE file = CreateFileW(wide(path).c_str(), GENERIC_READ, FILE_SHARE_READ, nullptr, OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (file == INVALID_HANDLE_VALUE) return false;
    LARGE_INTEGER size;
    DWORD read = 0;
    bool ok = GetFileSizeEx(file, &size) && size.QuadPart < (1 << 30);
    if (ok) {
        out.resize((size_t)size.QuadPart);
        ok = ReadFile(file, out.data(), (DWORD)out.size(), &read, nullptr) && read == out.size();
    }
    CloseHandle(file);
    return ok;
}

// Detached, a joinable thread left at game exit would take the game down
static std::atomic<int> saving;

// Encoding takes a frame or two, so it runs on its own thread
EXPORT int bloodstains_save(int index, const char *path) {
    if (index < 0 || index >= (int)kept.size() || !kept[index].you.ring.nodes) return 0;
    ++saving;
    std::thread([k = std::move(kept[index]), target = std::string(path)] {
        u32 clips = k.killer.ring.nodes ? 2 : 1;
        std::vector<u8> out((const u8 *)&clips, (const u8 *)&clips + 4);
        write_clip(k.you, out);
        if (clips == 2) write_clip(k.killer, out);
        write_file(target.c_str(), out.data(), out.size());
        --saving;
    }).detach();
    kept[index] = Kept();
    return 1;
}

EXPORT const char *bloodstains_folder(const char *name) {
    static std::string out;
    wchar_t appdata[1024];
    DWORD n = GetEnvironmentVariableW(L"APPDATA", appdata, 1024);
    if (!n || n >= 1024) return nullptr;
    std::wstring path = appdata;
    for (const wchar_t *part : { L"\\Fatshark", L"\\Darktide", L"\\BloodStains" }) {
        path += part;
        CreateDirectoryW(path.c_str(), nullptr);
    }
    if (name && *name) {
        path += L"\\" + wide(name);
        CreateDirectoryW(path.c_str(), nullptr);
    }
    int n_out = WideCharToMultiByte(CP_UTF8, 0, path.c_str(), -1, nullptr, 0, nullptr, nullptr);
    out.assign(n_out > 0 ? n_out - 1 : 0, '\0');
    if (n_out > 1) WideCharToMultiByte(CP_UTF8, 0, path.c_str(), -1, &out[0], n_out, nullptr, nullptr);
    return out.c_str();
}

EXPORT int bloodstains_write(const char *path, const char *bytes, int length) {
    return write_file(path, bytes, (size_t)length);
}

static std::vector<u8> last_read;

EXPORT int bloodstains_read(const char *path, const char **out) {
    if (!read_file(path, last_read)) return -1;
    *out = (const char *)last_read.data();
    return (int)last_read.size();
}

EXPORT int bloodstains_remove(const char *path) {
    while (saving) Sleep(1);
    return DeleteFileW(wide(path).c_str());
}

// Playback

struct Loaded {
    std::vector<u8> clips[2];
    u32 count;
};

struct Playing {
    u32 handle;
    int loaded;
    const Clip *clip;
    double start;
    bool posed;
    std::vector<float> before;
};

static Loaded loaded[16];
static Playing playing[16];
static std::vector<u8> file_bytes;

static void pose(Playing &p, u8 *unit, double now) {
    const Clip *clip = p.clip;
    const Rest *rest = (const Rest *)(clip + 1);
    const u8 *flags = (const u8 *)(rest + clip->count);
    const u8 *frames = flags + ((clip->count + 3) & ~3u);
    float f = (float)((now - p.start) / clip->step);
    f = f < 0 ? 0 : f > clip->frames - 1 ? (float)(clip->frames - 1) : f;
    u32 i = (u32)f;
    if (i > clip->frames - 2) i = clip->frames - 2;
    float w = f - i;
    const u8 *a = frames + (size_t)i * clip->frame_size, *b = a + clip->frame_size;
    float *locals = field<float *>(unit, engine.locals);
    u32 *dirty = field<u32 *>(unit, engine.dirty);
    for (u32 k = 0; k < clip->count; ++k) {
        u8 moves = flags[k];
        // Still bones only once, and where one sits or its scale stays the ghosts own
        if (!(moves & (ROTATES | MOVES)) && (p.posed || !moves)) continue;
        float *local = locals + (size_t)k * 16;
        if (moves & ROTATES) {
            const i16 *qa = (const i16 *)a, *qb = (const i16 *)b;
            float from[4] = { (float)qa[0], (float)qa[1], (float)qa[2], (float)qa[3] }, to[4] = { (float)qb[0], (float)qb[1], (float)qb[2], (float)qb[3] }, q[4];
            nlerp(from, to, w, q);
            quat_to_matrix(q, local);
            a += 8;
            b += 8;
        } else if (!p.posed) {
            quat_to_matrix(rest[k].q, local);
        }
        if (moves & MOVES) {
            const float *pa = (const float *)a, *pb = (const float *)b;
            for (int c = 0; c < 3; ++c) local[9 + c] = pa[c] + (pb[c] - pa[c]) * w;
            a += 12;
            b += 12;
        }
        dirty[(k + 1) >> 5] |= 1u << ((k + 1) & 31);
    }
    dirty[0] |= 1;
    engine.set_anim_moving(field<void *>(unit, engine.world), unit, 5);
    p.posed = true;
}

// When it needs the next call: the next sample, or the next frame while a ghost plays. you_at[3] is 1 with a position
EXPORT double bloodstains_frame(double now, float *you_at) {
    double wake = now + STEP;
    if (!started) return wake;
    last_now = now;
    const u8 *player = unit_of(you.handle);
    you_at[3] = 0;
    if (player) {
        record(you, player, now);
        memcpy(you_at, field<const float *>(player, engine.worlds) + 12, 12);
        you_at[3] = 1;
        if (you.due < wake) wake = you.due;
    }
    for (Ring &r : enemies) {
        if (!r.handle) continue;
        const u8 *unit = unit_of(r.handle);
        if (!unit && !r.gone) {
            r.gone = true;
            r.seen = now;
        }
        if (now - r.seen > (r.gone ? DEAD_KEEP : OUT_OF_RANGE)) r.handle = 0;
        else if (unit) {
            record(r, unit, now);
            if (r.due < wake) wake = r.due;
        }
    }
    for (Playing &p : playing) {
        if (!p.clip) continue;
        u8 *unit = unit_of(p.handle);
        if (unit) {
            pose(p, unit, now);
            wake = now;
        } else {
            p.clip = nullptr;
        }
    }
    return wake;
}

// A power cut can leave a file cut short or all zeros, reading that would take the game down
static bool whole(const std::vector<u8> &file) {
    u32 clips = file.size() >= 4 ? *(const u32 *)file.data() : 0;
    if (clips != 1 && clips != 2) return false;
    size_t at = 4;
    for (u32 c = 0; c < clips; ++c) {
        if (at + 4 > file.size()) return false;
        at += 4 + (size_t)*(const u32 *)&file[at];
    }
    return at == file.size();
}

EXPORT int bloodstains_load(const char *path) {
    while (saving) Sleep(1);
    for (int i = 0; i < 16; ++i) {
        Loaded &l = loaded[i];
        if (l.count) continue;
        if (!read_file(path, file_bytes) || !whole(file_bytes)) return -1;
        u32 clips = *(const u32 *)file_bytes.data();
        size_t at = 4;
        for (u32 c = 0; c < clips; ++c) {
            u32 size = *(const u32 *)&file_bytes[at];
            read_clip(&file_bytes[at + 4], size, l.clips[c]);
            at += 4 + size;
        }
        l.count = clips;
        return i;
    }
    return -1;
}

static const Clip *clip_of(int index, int which) {
    return (const Clip *)loaded[index].clips[which].data();
}

EXPORT int bloodstains_clip(int index, int which, float *out) {
    if (index < 0 || index >= 16 || (u32)which >= loaded[index].count) return 0;
    const Clip *clip = clip_of(index, which);
    const Rest *rest = (const Rest *)(clip + 1);
    out[0] = (clip->frames - 1) * clip->step;
    memcpy(out + 1, rest[0].p, 12);
    memcpy(out + 4, rest[0].q, 16);
    return 1;
}

EXPORT int bloodstains_play(int index, int which, const void *lua_unit, double start) {
    u32 handle = handle_of(lua_unit);
    const u8 *unit = started ? unit_of(handle) : nullptr;
    if (!unit || index < 0 || index >= 16 || (u32)which >= loaded[index].count) return -1;
    if ((u32)field<i32>(unit, engine.nodes) != clip_of(index, which)->count) return -1;
    for (int i = 0; i < 16; ++i) {
        Playing &p = playing[i];
        if (p.clip) continue;
        const float *locals = field<const float *>(unit, engine.locals);
        p = { handle, index, clip_of(index, which), start, false, std::vector<float>(locals, locals + (size_t)clip_of(index, which)->count * 16) };
        return i;
    }
    return -1;
}

// Back to how it stood, the next clip on it only brings the bones it moves
EXPORT void bloodstains_stop(int index) {
    if (index < 0 || index >= 16 || !playing[index].clip) return;
    Playing &p = playing[index];
    p.clip = nullptr;
    u8 *unit = unit_of(p.handle);
    if (!unit) return;
    memcpy(field<float *>(unit, engine.locals), p.before.data(), p.before.size() * 4);
    u32 *dirty = field<u32 *>(unit, engine.dirty);
    for (u32 b = 0; b <= p.before.size() / 16; ++b) dirty[b >> 5] |= 1u << (b & 31);
    engine.set_anim_moving(field<void *>(unit, engine.world), unit, 5);
}

EXPORT void bloodstains_unload(int index) {
    if (index < 0 || index >= 16) return;
    for (Playing &p : playing)
        if (p.clip && p.loaded == index) p.clip = nullptr;
    loaded[index].count = 0;
    for (std::vector<u8> &c : loaded[index].clips) c = std::vector<u8>();
}

EXPORT void bloodstains_reset(void) {
    you.handle = 0;
    for (Ring &r : enemies) r.handle = 0;
    for (Playing &p : playing) p.clip = nullptr;
    for (int i = 0; i < 16; ++i) bloodstains_unload(i);
}
