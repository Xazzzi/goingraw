#pragma once
#include "font_atlas.h"
#include <cstdint>
#include <vector>

// Signed distance fields: ASCII 32 to 126 in two weights, then the icons of src/render/ui.zig.
struct FontAtlas {
    static constexpr uint32_t columns = FONT_COLUMNS, rows = FONT_ROWS, cell = 64;
    static constexpr uint32_t width = columns * cell, height = rows * cell;
    std::vector<std::vector<uint8_t>> levels; // each half the size of the one before
};

FontAtlas rasterizeFont();
