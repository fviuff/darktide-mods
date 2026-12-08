#include "manifest.h"
#include "cooked.h"

#include <algorithm>
#include <fstream>
#include <iomanip>
#include <map>
#include <sstream>
#include <tuple>

namespace ca {

// what a resource costs in game: loaded with its package (a texture's resident part unpacked, other files and
// streams as stored) and texture mips streamed in while on screen
static std::pair<i64, i64> resource_memory(const ResourceSpec &spec) {
    std::error_code ec;
    i64 loaded = static_cast<i64>(fs::file_size(spec.source, ec));
    if (ec) loaded = 0;
    i64 streamed = 0;
    if (spec.engine_type == "texture") {
        std::ifstream file(spec.source, std::ios::binary);
        u32 head[3] = {};
        if (file.seekg(38) && file.read(reinterpret_cast<char *>(head), sizeof(head)) && head[0] == 1) loaded = head[2];
    }
    if (spec.stream_source) {
        const i64 size = static_cast<i64>(fs::file_size(*spec.stream_source, ec));
        if (!ec) (spec.engine_type == "texture" ? streamed : loaded) += size;
    }
    return {loaded, streamed};
}

JsonValue build_manifest(const std::vector<AssetSpec> &assets, const BuildPayload &payload, size_t package_count,
                         size_t bundle_count, const std::vector<SkippedAsset> &skipped) {
    std::map<std::string, const ValidatedResource *> validated;
    for (const auto &item : payload.resources) validated[item.spec.typed_key()] = &item;
    JsonValue asset_rows = JsonValue::array_value();

    for (const auto &asset : assets) {
        JsonValue resources = JsonValue::array_value();
        const ResourceSpec *package = nullptr;
        i64 asset_loaded = 0, asset_streamed = 0;
        for (const auto &spec : asset.resources) {
            if (spec.engine_type == "package") {
                package = &spec;
                continue;
            }
            const auto found = validated.find(spec.typed_key());
            if (found == validated.end()) throw PatcherError("manifest resource was not validated: " + spec.engine_type + "/" + spec.name);
            const ValidatedResource &item = *found->second;
            JsonValue row = JsonValue::object_value();
            row.set("engine_type", JsonValue::string_value(spec.engine_type));
            row.set("name", JsonValue::string_value(spec.name));
            if (!item.stream_name.empty()) row.set("stream", JsonValue::string_value(item.stream_name));
            const auto memory = resource_memory(spec);
            row.set("loaded_bytes", JsonValue::integer_value(memory.first));
            row.set("streamed_bytes", JsonValue::integer_value(memory.second));
            asset_loaded += memory.first;
            asset_streamed += memory.second;
            resources.array.push_back(std::move(row));
        }
        if (!package) throw PatcherError("asset has no package resource: " + asset.logical_id);
        JsonValue row = JsonValue::object_value();
        row.set("logical_id", JsonValue::string_value(asset.logical_id));
        row.set("owner", JsonValue::string_value(asset.owner));
        row.set("id", JsonValue::string_value(asset.asset_id));
        row.set("kind", JsonValue::string_value(asset.kind));
        if (asset.unit_kind) row.set("unit_kind", JsonValue::string_value(*asset.unit_kind));
        row.set("package_name", JsonValue::string_value(package->name));
        JsonValue primary = JsonValue::object_value();
        primary.set("engine_type", JsonValue::string_value(asset.primary_engine_type));
        primary.set("name", JsonValue::string_value(asset.primary_name));
        row.set("primary", std::move(primary));
        row.set("resources", std::move(resources));
        row.set("loaded_bytes", JsonValue::integer_value(asset_loaded));
        row.set("streamed_bytes", JsonValue::integer_value(asset_streamed));
        asset_rows.array.push_back(std::move(row));
    }

    JsonValue patch = JsonValue::object_value();
    patch.set("resource_count", JsonValue::integer_value(static_cast<i64>(payload.resources.size())));
    patch.set("stream_count", JsonValue::integer_value(static_cast<i64>(payload.stream_sources.size())));
    patch.set("package_count", JsonValue::integer_value(static_cast<i64>(package_count)));
    patch.set("bundle_count", JsonValue::integer_value(static_cast<i64>(bundle_count)));

    JsonValue manifest = JsonValue::object_value();
    manifest.set("patch", std::move(patch));
    manifest.set("assets", std::move(asset_rows));
    JsonValue skipped_rows = JsonValue::array_value();
    for (const auto &item : skipped) {
        JsonValue row = JsonValue::object_value();
        row.set("folder", JsonValue::string_value(item.folder));
        row.set("reason", JsonValue::string_value(item.reason));
        skipped_rows.array.push_back(std::move(row));
    }
    manifest.set("skipped", std::move(skipped_rows));
    return manifest;
}

static std::string lua_string(const std::string &value) {
    std::string out = "\"";
    for (unsigned char c : value) {
        switch (c) {
            case '\a': out += "\\a"; break;
            case '\b': out += "\\b"; break;
            case '\f': out += "\\f"; break;
            case '\n': out += "\\n"; break;
            case '\r': out += "\\r"; break;
            case '\t': out += "\\t"; break;
            case '\v': out += "\\v"; break;
            case '\\': out += "\\\\"; break;
            case '"': out += "\\\""; break;
            default:
                if (c < 32 || c == 127) {
                    out.push_back('\\');
                    out.push_back(static_cast<char>('0' + (c / 100) % 10));
                    out.push_back(static_cast<char>('0' + (c / 10) % 10));
                    out.push_back(static_cast<char>('0' + c % 10));
                } else {
                    out.push_back(static_cast<char>(c));
                }
                break;
        }
    }
    out.push_back('"');
    return out;
}

static std::string lua_dump(const JsonValue &value, int level = 0) {
    const std::string indent(static_cast<size_t>(level) * 4, ' ');
    const std::string child(static_cast<size_t>(level + 1) * 4, ' ');
    switch (value.kind) {
        case JsonValue::Null: return "nil";
        case JsonValue::Boolean: return value.boolean ? "true" : "false";
        case JsonValue::Integer: return std::to_string(value.integer);
        case JsonValue::Number: {
            std::ostringstream out;
            out << std::setprecision(17) << value.number;
            return out.str();
        }
        case JsonValue::String: return lua_string(value.string);
        case JsonValue::Array: {
            if (value.array.empty()) return "{}";
            std::string out = "{\n";
            for (size_t i = 0; i < value.array.size(); ++i) {
                out += child + lua_dump(value.array[i], level + 1);
                out += i + 1 == value.array.size() ? "\n" : ",\n";
            }
            out += indent + "}";
            return out;
        }
        case JsonValue::Object: {
            bool any = false;
            for (const auto &item : value.object) if (item.second.kind != JsonValue::Null) any = true;
            if (!any) return "{}";
            std::string out = "{\n";
            bool first = true;
            for (const auto &item : value.object) {
                if (item.second.kind == JsonValue::Null) continue;
                if (!first) out += ",\n";
                first = false;
                out += child + "[" + lua_string(item.first) + "] = " + lua_dump(item.second, level + 1);
            }
            out += "\n" + indent + "}";
            return out;
        }
    }
    return "nil";
}

static Bytes string_bytes(const std::string &value) {
    return Bytes(value.begin(), value.end());
}

Bytes json_bytes(const JsonValue &manifest) {
    return string_bytes(json_dump(manifest, 2));
}

Bytes lua_bytes(const JsonValue &manifest) {
    return string_bytes("-- Generated by custom-assets-patcher.exe. Do not edit by hand.\nreturn " + lua_dump(manifest) + "\n");
}

} // namespace ca
