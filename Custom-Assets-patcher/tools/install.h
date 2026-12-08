#pragma once

#include "common.h"

namespace ca {

// the patcher sits in <game>/tools and writes its manifest, state and log beside itself
struct Layout {
    fs::path executable;
    fs::path game_root;
    fs::path db;
    fs::path format_base;
    fs::path storage_base;
    fs::path manifest_json;
    fs::path manifest_lua;
    fs::path state;
    fs::path log;
};

Layout layout_for_executable(const fs::path &executable);

// up_to_date: nothing changed since the last install, so nothing was done
int install(const Layout &layout, bool &up_to_date);

} // namespace ca
