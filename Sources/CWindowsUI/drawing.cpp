#include "drawing.h"

#include <algorithm>
#include <cmath>

#include <d2d1helper.h>

namespace {

Graphics shared;

D2D1_COLOR_F color_of(tbw_color color) { return D2D1::ColorF(color.red, color.green, color.blue, color.alpha); }
D2D1_RECT_F rect_of(tbw_rect rect) {
    return D2D1::RectF(
        float(rect.x), float(rect.y), float(rect.x + rect.width), float(rect.y + rect.height)
    );
}

D2D1_ROUNDED_RECT rounded(tbw_rect rect, double radius) {
    float limited = float(std::max(0.0, std::min({radius, rect.width / 2, rect.height / 2})));
    return D2D1::RoundedRect(rect_of(rect), limited, limited);
}

Ref<ID2D1SolidColorBrush> brush(tbw_canvas *canvas, tbw_color color) {
    Ref<ID2D1SolidColorBrush> brush;
    canvas->target->CreateSolidColorBrush(color_of(color), brush.out());
    return brush;
}

Ref<ID2D1PathGeometry> path(const tbw_segment *segments, size_t count, bool even_odd, bool filled) {
    Ref<ID2D1PathGeometry> path;
    Ref<ID2D1GeometrySink> sink;
    if (!shared.drawing || FAILED(shared.drawing->CreatePathGeometry(path.out())) || FAILED(path->Open(sink.out()))) return {};
    sink->SetFillMode(even_odd ? D2D1_FILL_MODE_ALTERNATE : D2D1_FILL_MODE_WINDING);
    bool is_open = false;
    auto end = [&](D2D1_FIGURE_END kind) { if (is_open) sink->EndFigure(kind); is_open = false; };
    for (const tbw_segment *segment = segments; segment != segments + count; segment++) {
        const float *v = segment->values;
        if (segment->kind != tbw_segment_move && !is_open) continue;
        switch (segment->kind) {
        case tbw_segment_move:
            end(D2D1_FIGURE_END_OPEN);
            sink->BeginFigure({v[0], v[1]}, filled ? D2D1_FIGURE_BEGIN_FILLED : D2D1_FIGURE_BEGIN_HOLLOW);
            is_open = true;
            break;
        case tbw_segment_line: sink->AddLine({v[0], v[1]}); break;
        case tbw_segment_cubic: sink->AddBezier({{v[0], v[1]}, {v[2], v[3]}, {v[4], v[5]}}); break;
        case tbw_segment_arc:
            sink->AddArc({
                {v[5], v[6]}, {v[0], v[1]}, v[2],
                v[4] != 0 ? D2D1_SWEEP_DIRECTION_CLOCKWISE : D2D1_SWEEP_DIRECTION_COUNTER_CLOCKWISE,
                v[3] != 0 ? D2D1_ARC_SIZE_LARGE : D2D1_ARC_SIZE_SMALL
            });
            break;
        case tbw_segment_close: end(D2D1_FIGURE_END_CLOSED); break;
        }
    }
    end(D2D1_FIGURE_END_OPEN);
    return SUCCEEDED(sink->Close()) ? path : Ref<ID2D1PathGeometry>();
}

std::vector<std::wstring> font_files;

/// The app's own fonts; empty when one of them cannot be read.
Ref<IDWriteFontCollection1> own_fonts(IDWriteFactory *writing) {
    Ref<IDWriteFactory5> factory;
    Ref<IDWriteFontSetBuilder1> builder;
    if (font_files.empty() || FAILED(writing->QueryInterface(__uuidof(IDWriteFactory5), factory.out_void()))
        || FAILED(factory->CreateFontSetBuilder(builder.out()))) return {};
    for (const std::wstring &path : font_files) {
        Ref<IDWriteFontFile> file;
        if (FAILED(writing->CreateFontFileReference(path.c_str(), nullptr, file.out()))
            || FAILED(builder->AddFontFile(file.get()))) return {};
    }
    Ref<IDWriteFontSet> set;
    Ref<IDWriteFontCollection1> fonts;
    if (FAILED(builder->CreateFontSet(set.out())) || FAILED(factory->CreateFontCollectionFromFontSet(set.get(), fonts.out()))) {
        return {};
    }
    return fonts;
}

bool has_family(IDWriteFontCollection *fonts, const wchar_t *name) {
    UINT32 index;
    BOOL exists = FALSE;
    return fonts && SUCCEEDED(fonts->FindFamilyName(name, &index, &exists)) && exists;
}

} // namespace

Graphics *graphics() {
    if (!shared.drawing) {
        D2D1CreateFactory(
            D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory), nullptr, shared.drawing.out_void()
        );
    }
    if (!shared.writing) {
        DWriteCreateFactory(
            DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory), reinterpret_cast<IUnknown **>(shared.writing.out())
        );
        if (shared.writing) shared.fonts = own_fonts(shared.writing.get());
    }
    return shared.drawing && shared.writing ? &shared : nullptr;
}

void release_graphics() {
    shared.drawing.reset();
    shared.fonts.reset();
    shared.writing.reset();
}

void tbw_add_font(const char *path) { font_files.push_back(wide(path)); }

int tbw_has_font(const char *family) { return graphics() && has_family(shared.fonts.get(), wide(family).c_str()); }

void tbw_canvas_fill_rounded(tbw_canvas *canvas, tbw_rect rect, double radius, tbw_color color) {
    auto ink = brush(canvas, color);
    if (!ink) return;
    if (radius <= 0) canvas->target->FillRectangle(rect_of(rect), ink.get());
    else canvas->target->FillRoundedRectangle(rounded(rect, radius), ink.get());
}

void tbw_canvas_stroke_rounded(tbw_canvas *canvas, tbw_rect rect, double radius, double width, tbw_color color) {
    auto ink = brush(canvas, color);
    if (ink) canvas->target->DrawRoundedRectangle(rounded(rect, radius), ink.get(), float(width));
}

void tbw_canvas_fill_path(
    tbw_canvas *canvas, const struct tbw_segment *segments, size_t count, int even_odd,
    const struct tbw_stop *stops, size_t stop_count, double x0, double y0, double x1, double y1
) {
    if (!stop_count) return;
    auto shape = path(segments, count, even_odd != 0, true);
    if (!shape) return;
    if (stop_count == 1) {
        if (auto ink = brush(canvas, stops[0].color)) canvas->target->FillGeometry(shape.get(), ink.get());
        return;
    }
    std::vector<D2D1_GRADIENT_STOP> colors;
    for (size_t index = 0; index < stop_count; index++) {
        colors.push_back({stops[index].position, color_of(stops[index].color)});
    }
    Ref<ID2D1GradientStopCollection> collection;
    Ref<ID2D1LinearGradientBrush> ink;
    if (SUCCEEDED(canvas->target->CreateGradientStopCollection(colors.data(), UINT32(colors.size()), collection.out()))
        && SUCCEEDED(canvas->target->CreateLinearGradientBrush(
            D2D1::LinearGradientBrushProperties({float(x0), float(y0)}, {float(x1), float(y1)}), collection.get(), ink.out()
        ))) canvas->target->FillGeometry(shape.get(), ink.get());
}

void tbw_canvas_stroke_path(
    tbw_canvas *canvas, const struct tbw_segment *segments, size_t count, double width, tbw_color color
) {
    auto shape = path(segments, count, false, false);
    auto ink = brush(canvas, color);
    if (!shape || !ink) return;
    Ref<ID2D1StrokeStyle> round;
    shared.drawing->CreateStrokeStyle(
        D2D1::StrokeStyleProperties(
            D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_CAP_STYLE_ROUND, D2D1_LINE_JOIN_ROUND
        ), nullptr, 0, round.out()
    );
    canvas->target->DrawGeometry(shape.get(), ink.get(), float(width), round.get());
}

void tbw_canvas_push_transform(tbw_canvas *canvas, double x, double y, double scale) {
    D2D1_MATRIX_3X2_F current;
    canvas->target->GetTransform(&current);
    canvas->transforms.push_back(current);
    auto change = D2D1::Matrix3x2F::Scale(float(scale), float(scale)) * D2D1::Matrix3x2F::Translation(float(x), float(y));
    canvas->target->SetTransform(change * *D2D1::Matrix3x2F::ReinterpretBaseType(&current));
}

void tbw_canvas_pop_transform(tbw_canvas *canvas) {
    if (canvas->transforms.empty()) return;
    canvas->target->SetTransform(canvas->transforms.back());
    canvas->transforms.pop_back();
}

void tbw_canvas_push_clip(tbw_canvas *canvas, tbw_rect rect) {
    canvas->target->PushAxisAlignedClip(rect_of(rect), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE);
}
void tbw_canvas_pop_clip(tbw_canvas *canvas) { canvas->target->PopAxisAlignedClip(); }

void tbw_canvas_push_opacity(tbw_canvas *canvas, tbw_rect rect, double opacity) {
    canvas->target->PushLayer(
        D2D1::LayerParameters(
            rect_of(rect), nullptr, D2D1_ANTIALIAS_MODE_PER_PRIMITIVE, D2D1::IdentityMatrix(), float(opacity)
        ), nullptr
    );
}
void tbw_canvas_pop_opacity(tbw_canvas *canvas) { canvas->target->PopLayer(); }

tbw_text *tbw_text_create(const char *text, struct tbw_font font, double width, int wraps) {
    if (!graphics()) return nullptr;
    std::wstring family = wide(font.family);
    bool is_own = has_family(shared.fonts.get(), family.c_str());
    Ref<IDWriteTextFormat> format;
    if (FAILED(shared.writing->CreateTextFormat(
        is_own ? family.c_str() : L"Segoe UI", is_own ? shared.fonts.get() : nullptr,
        static_cast<DWRITE_FONT_WEIGHT>(font.weight), DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, float(font.size), L"en-us", format.out()
    ))) return nullptr;
    std::wstring content = wide(text);
    UINT32 length = UINT32(content.size());
    constexpr float unlimited = 100000;
    Ref<IDWriteTextLayout> layout;
    if (FAILED(shared.writing->CreateTextLayout(
        content.data(), length, format.get(), width < 0 ? unlimited : float(width), unlimited, layout.out()
    ))) return nullptr;
    layout->SetWordWrapping(wraps ? DWRITE_WORD_WRAPPING_WRAP : DWRITE_WORD_WRAPPING_NO_WRAP);
    layout->SetLineSpacing(DWRITE_LINE_SPACING_METHOD_UNIFORM, float(font.line_height), float(font.baseline));
    // Digits of one width, so a changing number does not move what is beside it.
    Ref<IDWriteTypography> figures;
    if (SUCCEEDED(shared.writing->CreateTypography(figures.out()))) {
        for (DWRITE_FONT_FEATURE_TAG feature : {
            DWRITE_FONT_FEATURE_TAG_TABULAR_FIGURES, DWRITE_FONT_FEATURE_TAG_KERNING, DWRITE_FONT_FEATURE_TAG_CONTEXTUAL_ALTERNATES
        }) figures->AddFontFeature({feature, 1});
        layout->SetTypography(figures.get(), {0, length});
    }
    Ref<IDWriteTextLayout1> spaced;
    if (font.tracking != 0 && SUCCEEDED(layout->QueryInterface(__uuidof(IDWriteTextLayout1), spaced.out_void()))) {
        spaced->SetCharacterSpacing(0, float(font.tracking), 0, {0, length});
    }
    if (!wraps && width >= 0) {
        Ref<IDWriteInlineObject> ellipsis;
        DWRITE_TRIMMING trimming = {DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
        if (SUCCEEDED(shared.writing->CreateEllipsisTrimmingSign(format.get(), ellipsis.out()))) {
            layout->SetTrimming(&trimming, ellipsis.get());
        }
    }
    DWRITE_TEXT_METRICS metrics = {};
    layout->GetMetrics(&metrics);
    // Up to a whole point, or rounding could break a line that just fits.
    double used = std::ceil(metrics.widthIncludingTrailingWhitespace);
    return new tbw_text{layout, {width < 0 ? used : std::min(used, width), std::ceil(metrics.height)}};
}

struct tbw_text_size tbw_text_measure(const tbw_text *text) { return text ? text->size : tbw_text_size{0, 0}; }

void tbw_text_free(tbw_text *text) { delete text; }

void tbw_canvas_draw_text(tbw_canvas *canvas, const tbw_text *text, double x, double y, int underlined, tbw_color color) {
    auto ink = brush(canvas, color);
    if (!text || !ink) return;
    text->layout->SetUnderline(underlined != 0, {0, UINT32_MAX});
    canvas->target->DrawTextLayout(
        {float(x), float(y)}, text->layout.get(), ink.get(), D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT
    );
}
