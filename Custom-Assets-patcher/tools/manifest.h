#pragma once

// the manifest the CustomAssets mod reads (Lua) and its JSON twin for people and tools

#include "assets.h"

#include <map>
#include <string>
#include <utility>
#include <vector>

namespace ca {

JsonValue build_manifest(const std::vector<AssetSpec> &assets, const BuildPayload &payload, size_t package_count,
                         size_t bundle_count, const std::vector<SkippedAsset> &skipped);
Bytes json_bytes(const JsonValue &manifest);
Bytes lua_bytes(const JsonValue &manifest);

} // namespace ca
