#define WIN32_LEAN_AND_MEAN
#include <windows.h>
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
    // Exception directory, the start and end of every function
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

// The node count is a movsxd [unit + nodes] in num_scene_graph_items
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

// The first thing animation_get_variable loads is the units state machine
static bool from_state_machine(const Image &image) {
    Function fn;
    if (!function_named(image, "stingray::plugin_api::unit::animation_get_variable", &fn)) return false;
    decode(image, fn, [&](const Instruction &x) {
        if (x.opcode == MOV && x.bits == 64 && on_object(x) && x.disp >= 0x100) {
            engine.machine = (u32)x.disp;
            return false;
        }
        return true;
    });
    return engine.machine != 0;
}

// The World.units binding is registered right after its name. It checks for a World and walks [world + count] units
// of [world + units], pushing [unit + handle] of each
static bool from_world_units(const Image &image) {
    u32 name = find_string(image, "units"), world_type = find_string(image, "World");
    u32 refs[16];
    u32 n = name && world_type ? lea_refs(image, name, refs, 16) : 0;
    for (u32 r = 0; r < n; ++r) {
        u32 binding = 0;
        int seen = 0;
        decode(image, refs[r], refs[r] + 64, [&](const Instruction &x) {
            if (++seen > 1 && x.opcode == LEA && x.base == RIP) {
                u32 target = rip_target(x);
                if (target >= image.text && target < image.text_end) binding = target;
                return false;
            }
            return true;
        });
        Function fn;
        if (!binding || !function_around(image, binding, &fn)) continue;
        bool checks_world = false;
        int world = NO_BASE;
        u32 count = 0, units = 0, handle = 0;
        decode(image, fn, [&](const Instruction &x) {
            if (x.opcode == LEA && x.base == RIP && rip_target(x) == world_type) checks_world = true;
            if (x.opcode == MOVSXD && on_object(x) && x.disp >= 0x100) {
                world = x.base;
                count = (u32)x.disp;
            } else if (x.opcode == MOV && x.bits == 64 && on_object(x) && x.base == world && x.disp >= 0x100) {
                units = (u32)x.disp;
            } else if (x.opcode == MOV && x.bits == 32 && on_object(x) && units && x.base != world && x.disp >= 0x100) {
                handle = (u32)x.disp;
            }
            return true;
        });
        if (checks_world && count && units && handle) {
            engine.world_unit_count = count;
            engine.world_units = units;
            engine.unit_handle = handle;
            return true;
        }
    }
    return false;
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
    else if (!from_state_machine(image)) error = "state machine not found";
    else if (!from_world_units(image)) error = "world units not found";
    else if ((engine.locals | engine.worlds | engine.dirty | engine.world | engine.nodes | engine.machine | engine.world_unit_count |
              engine.world_units | engine.unit_handle) >= 0x1000)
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
static const double SPACING = 0.75 * STEP;
static const double ENEMY_SECONDS = 2;
static const float REACH = 10;
// Out of reach this long and its ring goes, a dead ones ring is kept a while for the killer
static const double OUT_OF_REACH = 2;
static const double DEAD_KEEP = 3;
static const i32 MIN_NODES = 60;
static const u32 SWEEP = 512;
static const int MAX_ENEMIES = 32;

struct Ring {
    u32 handle;
    u32 nodes;
    float distance;
    u32 capacity;
    u32 written;
    double seen;
    bool gone;
    std::vector<double> times;
    std::vector<float> frames;
};

static Ring you;
static Ring enemies[MAX_ENEMIES];
static u32 sweep_at;

static void start_ring(Ring &r, u32 handle, u32 nodes, double seconds) {
    r.handle = handle;
    r.nodes = nodes;
    r.capacity = (u32)ceil(seconds / SPACING) + 2;
    r.written = 0;
    r.gone = false;
    r.times.resize(r.capacity);
    r.frames.resize((size_t)r.capacity * nodes * 16);
}

static double ring_time(const Ring &r, u32 n) {
    return r.times[n % r.capacity];
}

static const float *ring_frame(const Ring &r, u32 n) {
    return r.frames.data() + (size_t)(n % r.capacity) * r.nodes * 16;
}

static void record(Ring &r, const u8 *unit, double now) {
    if (r.written && now - ring_time(r, r.written - 1) < SPACING) return;
    u32 slot = r.written % r.capacity;
    memcpy(r.frames.data() + (size_t)slot * r.nodes * 16, field<const float *>(unit, engine.locals), (size_t)r.nodes * 64);
    r.times[slot] = now;
    ++r.written;
}

static Ring *enemy_with(u32 handle) {
    for (Ring &r : enemies)
        if (r.handle == handle) return &r;
    return nullptr;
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

enum { ROTATES = 1, MOVES = 2 };

struct Playing {
    u32 handle;
    int loaded;
    const Clip *clip;
    double start;
    bool posed;
};

static Playing playing[48];

static bool is_ghost(u32 handle) {
    for (const Playing &p : playing)
        if (p.clip && p.handle == handle) return true;
    return false;
}

static float distance_to(const u8 *unit, const float *me) {
    const float *at = field<const float *>(unit, engine.worlds) + 12;
    float dx = at[0] - me[0], dy = at[1] - me[1], dz = at[2] - me[2];
    return sqrtf(dx * dx + dy * dy + dz * dz);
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

static void sweep(const u8 *player, double now) {
    const u8 *world = field<const u8 *>(player, engine.world);
    i32 count = field<i32>(world, engine.world_unit_count);
    u8 *const *units = field<u8 *const *>(world, engine.world_units);
    const float *me = field<const float *>(player, engine.worlds) + 12;
    for (u32 k = 0; k < SWEEP && k < (u32)count; ++k) {
        if (sweep_at >= (u32)count) sweep_at = 0;
        const u8 *unit = units[sweep_at++];
        i32 nodes = field<i32>(unit, engine.nodes);
        if (unit == player || !field<void *>(unit, engine.machine) || nodes < MIN_NODES) continue;
        float distance = distance_to(unit, me);
        if (distance > REACH) continue;
        u32 handle = field<u32>(unit, engine.unit_handle);
        if (is_ghost(handle) || enemy_with(handle)) continue;
        Ring *r = free_ring(distance);
        if (!r) continue;
        start_ring(*r, handle, (u32)nodes, ENEMY_SECONDS);
        r->distance = distance;
        r->seen = now;
    }
}

static void pose(Playing &p, u8 *unit, double now) {
    const Clip *clip = p.clip;
    const Rest *rest = (const Rest *)(clip + 1);
    const u8 *flags = (const u8 *)(rest + clip->count);
    const u8 *frames = flags + ((clip->count + 3) & ~3u);
    float f = (float)((now - p.start) / clip->step);
    f = f < 0 ? 0 : f > clip->frames - 1 ? (float)(clip->frames - 1) : f;
    u32 i = (u32)f;
    if (i > clip->frames - 2) i = clip->frames - 2;
    float w = f - i, v = 1 - w;
    const u8 *a = frames + (size_t)i * clip->frame_size, *b = a + clip->frame_size;
    u32 nodes = (u32)field<i32>(unit, engine.nodes);
    float *locals = field<float *>(unit, engine.locals);
    u32 *dirty = field<u32 *>(unit, engine.dirty);
    for (u32 k = 0; k < clip->count; ++k) {
        u8 moves = flags[k];
        float q[4], pos[3];
        if (moves & ROTATES) {
            const i16 *qa = (const i16 *)a, *qb = (const i16 *)b;
            float length = 0;
            for (int c = 0; c < 4; ++c) {
                q[c] = qa[c] * v + qb[c] * w;
                length += q[c] * q[c];
            }
            length = sqrtf(length);
            for (int c = 0; c < 4; ++c) q[c] /= length;
            a += 8;
            b += 8;
        } else {
            memcpy(q, rest[k].q, 16);
        }
        if (moves & MOVES) {
            const float *pa = (const float *)a, *pb = (const float *)b;
            for (int c = 0; c < 3; ++c) pos[c] = pa[c] * v + pb[c] * w;
            a += 12;
            b += 12;
        } else {
            memcpy(pos, rest[k].p, 12);
        }
        // Still nodes only once, scale stays the ghosts own
        if (k >= nodes || (!moves && p.posed)) continue;
        float *local = locals + (size_t)k * 16;
        quat_to_matrix(q, local);
        memcpy(local + 9, pos, 12);
        dirty[(k + 1) >> 5] |= 1u << ((k + 1) & 31);
    }
    dirty[0] |= 1;
    engine.set_anim_moving(field<void *>(unit, engine.world), unit, 5);
    p.posed = true;
}

EXPORT void bloodstains_follow(uint32_t handle, float seconds) {
    const u8 *unit = started ? unit_of(handle) : nullptr;
    if (!unit) {
        you.handle = 0;
        return;
    }
    if (handle == you.handle && (u32)ceil(seconds / SPACING) + 2 == you.capacity) return;
    start_ring(you, handle, (u32)field<i32>(unit, engine.nodes), seconds);
}

EXPORT int bloodstains_frame(double now, float *you_at) {
    if (!started) return 0;
    const u8 *player = unit_of(you.handle);
    const float *me = player ? field<const float *>(player, engine.worlds) + 12 : nullptr;
    if (player) {
        record(you, player, now);
        memcpy(you_at, me, 12);
    }
    for (Ring &r : enemies) {
        if (!r.handle) continue;
        const u8 *unit = unit_of(r.handle);
        if (!unit) {
            if (!r.gone) r.seen = now;
            r.gone = true;
            if (now - r.seen > DEAD_KEEP) r.handle = 0;
            continue;
        }
        if (me) {
            r.distance = distance_to(unit, me);
            if (r.distance <= REACH) r.seen = now;
        }
        if (now - r.seen > OUT_OF_REACH) {
            r.handle = 0;
            continue;
        }
        record(r, unit, now);
    }
    if (player) sweep(player, now);
    for (Playing &p : playing) {
        if (!p.clip) continue;
        u8 *unit = unit_of(p.handle);
        if (unit) pose(p, unit, now);
        else p.clip = nullptr;
    }
    return player != nullptr;
}

// Deaths

struct Window {
    u32 nodes;
    double from, to;
    std::vector<double> times;
    std::vector<float> frames;
};

struct Kept {
    Window you, killer;
};

static std::vector<Kept> kept;

// From the frame at or before from, so the first output frame has two to blend
static bool copy_window(const Ring &r, double from, double to, Window &w) {
    if (!r.written) return false;
    u32 oldest = r.written > r.capacity ? r.written - r.capacity : 0, first = oldest;
    while (first + 1 < r.written && ring_time(r, first + 1) <= from) ++first;
    u32 count = r.written - first;
    w.nodes = r.nodes;
    w.from = from > ring_time(r, first) ? from : ring_time(r, first);
    w.to = to;
    w.times.resize(count);
    w.frames.resize((size_t)count * r.nodes * 16);
    for (u32 n = 0; n < count; ++n) {
        w.times[n] = ring_time(r, first + n);
        memcpy(w.frames.data() + (size_t)n * r.nodes * 16, ring_frame(r, first + n), (size_t)r.nodes * 64);
    }
    return count >= 2;
}

EXPORT int bloodstains_keep(double from, double to, uint32_t killer, double killer_from) {
    if (!started) return -1;
    Kept k;
    if (!copy_window(you, from, to, k.you)) return -1;
    const Ring *r = killer ? enemy_with(killer) : nullptr;
    if (r) copy_window(*r, killer_from, to, k.killer);
    kept.push_back(std::move(k));
    return (int)kept.size() - 1;
}

EXPORT void bloodstains_drop(int index) {
    if (index >= 0 && index < (int)kept.size()) kept[index] = Kept();
}

EXPORT void bloodstains_forget(void) {
    kept.clear();
}

// Saving

static const double TURN_TOLERANCE = 0.003;
static const float MOVE_TOLERANCE = 0.0005f;
static const float POSITION_UNIT = 1.0f / 16384;
static const float SMALLEST = 32767 * 1.41421356f;

static void put(std::vector<u8> &out, i64 v) {
    u64 z = ((u64)v << 1) ^ (u64)(v >> 63);
    for (; z >= 0x80; z >>= 7) out.push_back((u8)(z | 0x80));
    out.push_back((u8)z);
}

static i64 take(const u8 *&at) {
    u64 z = 0;
    for (int shift = 0;; shift += 7) {
        u8 b = *at++;
        z |= (u64)(b & 0x7f) << shift;
        if (b < 0x80) break;
    }
    return (i64)(z >> 1) ^ -(i64)(z & 1);
}

static i64 to_units(float v) {
    return (i64)llroundf(v / POSITION_UNIT);
}

template <class Misses> static void keys_of(u32 frames, Misses misses, std::vector<u32> &keys) {
    keys.assign(1, 0);
    for (u32 i = 0; i + 1 < frames;) {
        u32 j = i + 1;
        for (bool fits = true; fits && j + 1 < frames;) {
            for (u32 m = i + 1; m <= j && fits; ++m) fits = !misses(i, j + 1, m);
            if (fits) ++j;
        }
        keys.push_back(j);
        i = j;
    }
}

static void put_keys(std::vector<u8> &out, const std::vector<u32> &keys) {
    put(out, (i64)keys.size());
    for (size_t n = 0; n < keys.size(); ++n) put(out, keys[n] - (n ? keys[n - 1] : 0));
}

static void pack_window(const Window &w, std::vector<u8> &out) {
    u32 count = (u32)w.times.size(), nodes = w.nodes;
    u32 frames = (u32)((w.to - w.from) / STEP + 1e-3) + 1;
    if (frames < 2) frames = 2;
    double start = w.to - (frames - 1) * STEP;
    std::vector<float> rq((size_t)count * nodes * 4), q((size_t)frames * nodes * 4), p((size_t)frames * nodes * 3);
    for (u32 n = 0; n < count; ++n)
        for (u32 k = 0; k < nodes; ++k) matrix_to_quat(w.frames.data() + ((size_t)n * nodes + k) * 16, &rq[((size_t)n * nodes + k) * 4]);
    u32 n = 0;
    for (u32 f = 0; f < frames; ++f) {
        double t = start + f * STEP;
        while (n + 2 < count && w.times[n + 1] <= t) ++n;
        float blend = (float)((t - w.times[n]) / (w.times[n + 1] - w.times[n]));
        blend = blend < 0 ? 0 : blend > 1 ? 1 : blend;
        for (u32 k = 0; k < nodes; ++k) {
            float *qq = &q[((size_t)f * nodes + k) * 4];
            const float *pa = w.frames.data() + ((size_t)n * nodes + k) * 16 + 9, *pb = pa + (size_t)nodes * 16;
            nlerp(&rq[((size_t)n * nodes + k) * 4], &rq[((size_t)(n + 1) * nodes + k) * 4], blend, qq);
            // One hemisphere throughout, so keys blend without a sign check
            const float *before = f ? qq - (size_t)nodes * 4 : nullptr;
            if (before && qq[0] * before[0] + qq[1] * before[1] + qq[2] * before[2] + qq[3] * before[3] < 0)
                for (int c = 0; c < 4; ++c) qq[c] = -qq[c];
            for (int c = 0; c < 3; ++c) p[((size_t)f * nodes + k) * 3 + c] = pa[c] + (pb[c] - pa[c]) * blend;
        }
    }
    const auto Q = [&](u32 f, u32 k) { return &q[((size_t)f * nodes + k) * 4]; };
    const auto P = [&](u32 f, u32 k) { return &p[((size_t)f * nodes + k) * 3]; };
    std::vector<u8> stream;
    put(stream, nodes);
    put(stream, frames);
    std::vector<u8> flags(nodes);
    for (u32 k = 0; k < nodes; ++k) {
        for (u32 f = 1; f < frames; ++f) {
            const float *a = Q(0, k), *b = Q(f, k);
            float dot = a[0] * b[0] + a[1] * b[1] + a[2] * b[2] + a[3] * b[3];
            if (dot * dot < 0.999998f) flags[k] |= ROTATES;
            for (int c = 0; c < 3; ++c)
                if (fabsf(P(0, k)[c] - P(f, k)[c]) > 1e-4f) flags[k] |= MOVES;
        }
        stream.push_back(flags[k]);
    }
    double cos_half = cos(TURN_TOLERANCE / 2);
    std::vector<u32> keys;
    for (u32 k = 0; k < nodes; ++k) {
        keys.assign(1, 0);
        if (flags[k] & ROTATES) {
            keys_of(frames, [&](u32 a, u32 b, u32 m) {
                float blended[4];
                nlerp(Q(a, k), Q(b, k), (float)(m - a) / (b - a), blended);
                const float *real = Q(m, k);
                double dot = (double)blended[0] * real[0] + (double)blended[1] * real[1] + (double)blended[2] * real[2] + (double)blended[3] * real[3];
                return fabs(dot) < cos_half;
            }, keys);
            put(stream, (i64)keys.size());
        }
        // Largest component left out, rebuilt from the other three, its place rides along with the key time
        i64 last[3] = {};
        for (size_t n = 0; n < keys.size(); ++n) {
            const float *qq = Q(keys[n], k);
            int big = 0;
            for (int c = 1; c < 4; ++c)
                if (fabsf(qq[c]) > fabsf(qq[big])) big = c;
            float sign = qq[big] < 0 ? -SMALLEST : SMALLEST;
            put(stream, (i64)(keys[n] - (n ? keys[n - 1] : 0)) * 4 + big);
            for (int c = 0, i = 0; c < 4; ++c) {
                if (c == big) continue;
                i64 v = (i64)llroundf(qq[c] * sign);
                put(stream, v - last[i]);
                last[i++] = v;
            }
        }
        keys.assign(1, 0);
        if (flags[k] & MOVES) {
            keys_of(frames, [&](u32 a, u32 b, u32 m) {
                float wgt = (float)(m - a) / (b - a);
                for (int c = 0; c < 3; ++c)
                    if (fabsf(P(a, k)[c] + (P(b, k)[c] - P(a, k)[c]) * wgt - P(m, k)[c]) > MOVE_TOLERANCE) return true;
                return false;
            }, keys);
            put_keys(stream, keys);
        }
        i64 moved[3] = {};
        for (u32 key : keys)
            for (int c = 0; c < 3; ++c) {
                i64 v = to_units(P(key, k)[c]);
                put(stream, v - moved[c]);
                moved[c] = v;
            }
    }
    u32 size = (u32)stream.size();
    out.insert(out.end(), (const u8 *)&size, (const u8 *)&size + 4);
    out.insert(out.end(), stream.begin(), stream.end());
}

// Loading turns the keys back into a frame for every step, playback then only blends two neighbours

static void read_keys(const u8 *&at, std::vector<u32> &keys) {
    keys.resize((size_t)take(at));
    for (size_t n = 0; n < keys.size(); ++n) keys[n] = (u32)take(at) + (n ? keys[n - 1] : 0);
}

static void unpack_clip(const u8 *at, std::vector<u8> &out) {
    u32 nodes = (u32)take(at), frames = (u32)take(at);
    const u8 *flags = at;
    at += nodes;
    u32 frame_size = 0;
    std::vector<u32> offset(nodes);
    for (u32 k = 0; k < nodes; ++k) {
        offset[k] = frame_size;
        frame_size += (flags[k] & ROTATES ? 8 : 0) + (flags[k] & MOVES ? 12 : 0);
    }
    u32 flags_size = (nodes + 3) & ~3u;
    size_t size = sizeof(Clip) + nodes * sizeof(Rest) + flags_size + (size_t)frames * frame_size;
    out.assign(size, 0);
    Clip *clip = (Clip *)out.data();
    *clip = { (u32)size, nodes, frames, (float)STEP, frame_size };
    Rest *rest = (Rest *)(clip + 1);
    u8 *frame_bytes = (u8 *)(rest + nodes) + flags_size;
    memcpy(rest + nodes, flags, nodes);
    std::vector<u32> keys;
    std::vector<float> values;
    for (u32 k = 0; k < nodes; ++k) {
        keys.resize(flags[k] & ROTATES ? (size_t)take(at) : 1);
        values.resize(keys.size() * 4);
        i64 last[3] = {};
        for (size_t n = 0; n < keys.size(); ++n) {
            i64 code = take(at);
            int big = (int)(code & 3);
            float *q = &values[n * 4], sum = 0;
            keys[n] = (u32)(code >> 2) + (n ? keys[n - 1] : 0);
            for (int c = 0, i = 0; c < 4; ++c) {
                if (c == big) continue;
                q[c] = (last[i++] += take(at)) / SMALLEST;
                sum += q[c] * q[c];
            }
            q[big] = sqrtf(sum < 1 ? 1 - sum : 0);
        }
        memcpy(rest[k].q, &values[0], 16);
        const i16 *before = nullptr;
        for (u32 f = 0, s = 0; (flags[k] & ROTATES) && f < frames; ++f) {
            while (s + 2 < keys.size() && keys[s + 1] <= f) ++s;
            float q[4];
            nlerp(&values[s * 4], &values[(s + 1) * 4], (float)(f - keys[s]) / (keys[s + 1] - keys[s]), q);
            i16 *packed = (i16 *)(frame_bytes + (size_t)f * frame_size + offset[k]);
            for (int c = 0; c < 4; ++c) packed[c] = pack(q[c]);
            if (before && packed[0] * before[0] + packed[1] * before[1] + packed[2] * before[2] + packed[3] * before[3] < 0)
                for (int c = 0; c < 4; ++c) packed[c] = (i16)-packed[c];
            before = packed;
        }
        keys.assign(1, 0);
        if (flags[k] & MOVES) read_keys(at, keys);
        values.resize(keys.size() * 3);
        i64 moved[3] = {};
        for (size_t n = 0; n < keys.size(); ++n)
            for (int c = 0; c < 3; ++c) values[n * 3 + c] = (moved[c] += take(at)) * POSITION_UNIT;
        memcpy(rest[k].p, &values[0], 12);
        for (u32 f = 0, s = 0; (flags[k] & MOVES) && f < frames; ++f) {
            while (s + 2 < keys.size() && keys[s + 1] <= f) ++s;
            float wgt = (float)(f - keys[s]) / (keys[s + 1] - keys[s]);
            float *pos = (float *)(frame_bytes + (size_t)f * frame_size + offset[k] + (flags[k] & ROTATES ? 8 : 0));
            for (int c = 0; c < 3; ++c) pos[c] = values[s * 3 + c] + (values[(s + 1) * 3 + c] - values[s * 3 + c]) * wgt;
        }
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
    return ok && MoveFileExW(temp.c_str(), target.c_str(), MOVEFILE_REPLACE_EXISTING);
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

// Packing takes a few frames, so it runs beside the game
EXPORT int bloodstains_save(int index, const char *path) {
    if (index < 0 || index >= (int)kept.size() || kept[index].you.times.size() < 2) return 0;
    ++saving;
    std::thread([k = std::move(kept[index]), target = std::string(path)] {
        u32 clips = k.killer.times.size() >= 2 ? 2 : 1;
        std::vector<u8> out((const u8 *)&clips, (const u8 *)&clips + 4);
        pack_window(k.you, out);
        if (clips == 2) pack_window(k.killer, out);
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
    return DeleteFileW(wide(path).c_str());
}

// Playback

struct Loaded {
    std::vector<u8> clips[2];
    u32 count;
};

static Loaded loaded[64];
static std::vector<u8> file_bytes;

EXPORT int bloodstains_load(const char *path) {
    while (saving) Sleep(1);
    for (int i = 0; i < 64; ++i) {
        Loaded &l = loaded[i];
        if (l.count) continue;
        if (!read_file(path, file_bytes)) return -1;
        u32 clips = *(const u32 *)file_bytes.data();
        size_t at = 4;
        for (u32 c = 0; c < clips; ++c) {
            unpack_clip(&file_bytes[at + 4], l.clips[c]);
            at += 4 + *(const u32 *)&file_bytes[at];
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
    if (index < 0 || index >= 64 || (u32)which >= loaded[index].count) return 0;
    const Clip *clip = clip_of(index, which);
    const Rest *rest = (const Rest *)(clip + 1);
    out[0] = (clip->frames - 1) * clip->step;
    memcpy(out + 1, rest[0].p, 12);
    memcpy(out + 4, rest[0].q, 16);
    return 1;
}

EXPORT int bloodstains_play(int index, int which, uint32_t handle, double start) {
    if (!started || index < 0 || index >= 64 || (u32)which >= loaded[index].count) return -1;
    if (Ring *r = enemy_with(handle)) r->handle = 0;
    for (int i = 0; i < 48; ++i)
        if (!playing[i].clip) {
            playing[i] = { handle, index, clip_of(index, which), start, false };
            return i;
        }
    return -1;
}

EXPORT void bloodstains_stop(int index) {
    if (index >= 0 && index < 48) playing[index].clip = nullptr;
}

EXPORT void bloodstains_unload(int index) {
    if (index < 0 || index >= 64) return;
    for (Playing &p : playing)
        if (p.clip && p.loaded == index) p.clip = nullptr;
    loaded[index].count = 0;
    for (std::vector<u8> &c : loaded[index].clips) c = std::vector<u8>();
}

// A new world, nothing of the old one may be touched again
EXPORT void bloodstains_reset(void) {
    you.handle = 0;
    for (Ring &r : enemies) r.handle = 0;
    for (Playing &p : playing) p.clip = nullptr;
}
