#pragma once
#include "ui.h"

#include <d2d1_1.h>
#include <dwrite_3.h>

#include <vector>

struct tbw_canvas {
    ID2D1RenderTarget *target;
    std::vector<D2D1_MATRIX_3X2_F> transforms;
};

struct tbw_text {
    Ref<IDWriteTextLayout> layout;
    tbw_text_size size;
};

/// The drawing libraries, loaded for the first window and let go with the last.
struct Graphics {
    Ref<ID2D1Factory> drawing;
    Ref<IDWriteFactory> writing;
    Ref<IDWriteFontCollection1> fonts;
};
/// `nullptr` when Windows cannot provide them.
Graphics *graphics();
void release_graphics();
