#define NOMINMAX
#include <d2d1_3.h>
#include <d2d1effects.h>
#include <d3d11.h>
#include <dcomp.h>
#include <dwmapi.h>
#include <dwrite_3.h>
#include <windows.h>
#include <wrl/client.h>
#include <algorithm>
#include <cmath>
#include <string>
#include <vector>
#include "include/canvas.h"

using Microsoft::WRL::ComPtr;

// MARK: the tools, made once, and again when the graphics card goes

static ComPtr<ID2D1Factory3> factory() {
  static ComPtr<ID2D1Factory3> made = [] {
    ComPtr<ID2D1Factory3> f;
    D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, __uuidof(ID2D1Factory3), nullptr, (void **)f.GetAddressOf());
    return f;
  }();
  return made;
}
static ComPtr<IDWriteFactory6> writer() {
  static ComPtr<IDWriteFactory6> made = [] {
    ComPtr<IDWriteFactory6> f;
    DWriteCreateFactory(DWRITE_FACTORY_TYPE_SHARED, __uuidof(IDWriteFactory6), (IUnknown **)f.GetAddressOf());
    return f;
  }();
  return made;
}

struct Shadow {
  uint64_t key = 0;
  ComPtr<ID2D1Bitmap1> picture;
  D2D1_POINT_2F at{};
  uint32_t used = 0;
};
struct Card {
  ComPtr<ID2D1Device2> device;
  ComPtr<IDCompositionDesktopDevice> compositor;
  /// For pictures and shadows.
  ComPtr<ID2D1DeviceContext2> side;
  std::vector<Shadow> shadows;
  uint32_t turn = 0;
};
static Card card;
static uint32_t generation = 1;

static bool ready() {
  if (card.device) return true;
  if (!factory()) return false;
  ComPtr<ID3D11Device> d3d;
  for (auto kind : {D3D_DRIVER_TYPE_HARDWARE, D3D_DRIVER_TYPE_WARP}) {
    if (SUCCEEDED(D3D11CreateDevice(nullptr, kind, nullptr, D3D11_CREATE_DEVICE_BGRA_SUPPORT, nullptr, 0, D3D11_SDK_VERSION, &d3d, nullptr, nullptr))) break;
  }
  ComPtr<IDXGIDevice> dxgi;
  Card next;
  if (!d3d || FAILED(d3d.As(&dxgi)) || FAILED(factory()->CreateDevice(dxgi.Get(), &next.device))) return false;
  if (FAILED(DCompositionCreateDevice2(next.device.Get(), __uuidof(IDCompositionDesktopDevice), (void **)next.compositor.GetAddressOf()))) return false;
  if (FAILED(next.device->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, next.side.GetAddressOf()))) return false;
  card = std::move(next);
  return true;
}
static void lost() {
  card = Card();
  generation++;
}

// MARK: what is being drawn

static ComPtr<ID2D1DeviceContext> pen;
static D2D1_MATRIX_3X2_F base = D2D1::Matrix3x2F::Identity(), now = D2D1::Matrix3x2F::Identity();

static D2D1_COLOR_F color(uint32_t c, float opacity = 1) {
  return {(c >> 16 & 255) / 255.f, (c >> 8 & 255) / 255.f, (c & 255) / 255.f, (c >> 24) / 255.f * opacity};
}
static ComPtr<ID2D1SolidColorBrush> brush(uint32_t c, float opacity = 1) {
  ComPtr<ID2D1SolidColorBrush> b;
  pen->CreateSolidColorBrush(color(c, opacity), &b);
  return b;
}
static void begin(ID2D1DeviceContext *context, D2D1_POINT_2F offset) {
  pen = context;
  pen->SetDpi(96, 96);
  base = D2D1::Matrix3x2F::Translation(offset.x, offset.y);
  now = D2D1::Matrix3x2F::Identity();
  pen->SetTransform(base);
  // Letters over nothing: no coloured edges.
  pen->SetTextAntialiasMode(D2D1_TEXT_ANTIALIAS_MODE_GRAYSCALE);
  pen->Clear(D2D1::ColorF(0, 0, 0, 0));
}
void hv_draw_transform(const float *m) {
  now = D2D1::Matrix3x2F(m[0], m[1], m[2], m[3], m[4], m[5]);
  if (pen) pen->SetTransform(now * base);
}

struct hv_stage {
  HWND window;
  uint32_t made = 0;
  int32_t width = 0, height = 0;
  ComPtr<IDCompositionTarget> target;
  ComPtr<IDCompositionVisual2> visual;
  ComPtr<IDCompositionSurface> surface;
};
hv_stage *hv_stage_make(int64_t window) {
  auto s = new hv_stage();
  s->window = (HWND)(intptr_t)window;
  return s;
}
void hv_stage_free(hv_stage *s) { delete s; }

bool hv_stage_begin(hv_stage *s, int32_t width, int32_t height) {
  if (pen || width <= 0 || height <= 0 || !ready()) return false;
  if (s->made != generation) {
    s->target.Reset();
    s->visual.Reset();
    s->surface.Reset();
    if (FAILED(card.compositor->CreateTargetForHwnd(s->window, TRUE, &s->target)) || FAILED(card.compositor->CreateVisual(&s->visual))) return false;
    s->target->SetRoot(s->visual.Get());
    s->made = generation;
  }
  // Room to spare, so that something that grows does not take a new surface a frame.
  if (!s->surface || width > s->width || height > s->height || (int64_t)s->width * s->height > 4 * (int64_t)(width + 128) * (height + 128)) {
    s->width = (width + 127) / 128 * 128;
    s->height = (height + 127) / 128 * 128;
    s->surface.Reset();
    if (FAILED(card.compositor->CreateSurface(s->width, s->height, DXGI_FORMAT_B8G8R8A8_UNORM, DXGI_ALPHA_MODE_PREMULTIPLIED, &s->surface))) {
      lost();
      return false;
    }
    s->visual->SetContent(s->surface.Get());
  }
  ComPtr<ID2D1DeviceContext> context;
  POINT offset{};
  if (FAILED(s->surface->BeginDraw(nullptr, __uuidof(ID2D1DeviceContext), (void **)context.GetAddressOf(), &offset))) {
    lost();
    return false;
  }
  begin(context.Get(), {(float)offset.x, (float)offset.y});
  return true;
}
bool hv_stage_end(hv_stage *s, float x, float y) {
  if (!pen) return false;
  pen.Reset();
  if (FAILED(s->surface->EndDraw()) || FAILED(s->visual->SetOffsetX(x)) || FAILED(s->visual->SetOffsetY(y)) || FAILED(card.compositor->Commit())) {
    lost();
    return false;
  }
  return true;
}

static ComPtr<ID2D1Bitmap1> picture;
bool hv_picture_begin(int32_t width, int32_t height) {
  if (pen || !ready()) return false;
  auto to = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET, D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96, 96);
  picture.Reset();
  if (FAILED(card.side->CreateBitmap({(UINT32)width, (UINT32)height}, nullptr, 0, to, &picture))) return false;
  card.side->SetTarget(picture.Get());
  card.side->BeginDraw();
  begin(card.side.Get(), {0, 0});
  return true;
}
bool hv_picture_end(uint8_t *pixels) {
  if (!pen) return false;
  pen.Reset();
  card.side->SetTransform(D2D1::Matrix3x2F::Identity());
  bool ok = SUCCEEDED(card.side->EndDraw());
  card.side->SetTarget(nullptr);
  auto size = picture->GetPixelSize();
  auto from = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_CPU_READ | D2D1_BITMAP_OPTIONS_CANNOT_DRAW,
                                      D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96, 96);
  ComPtr<ID2D1Bitmap1> copy;
  D2D1_MAPPED_RECT map{};
  ok = ok && SUCCEEDED(card.side->CreateBitmap(size, nullptr, 0, from, &copy)) && SUCCEEDED(copy->CopyFromBitmap(nullptr, picture.Get(), nullptr)) &&
       SUCCEEDED(copy->Map(D2D1_MAP_OPTIONS_READ, &map));
  if (ok) {
    for (UINT32 y = 0; y < size.height; y++) memcpy(pixels + (size_t)y * size.width * 4, map.bits + (size_t)y * map.pitch, (size_t)size.width * 4);
    copy->Unmap();
  } else {
    lost();
  }
  picture.Reset();
  return ok;
}

// MARK: shapes

static ComPtr<ID2D1PathGeometry> shape(hv_path p) {
  ComPtr<ID2D1PathGeometry> g;
  ComPtr<ID2D1GeometrySink> to;
  if (!factory() || FAILED(factory()->CreatePathGeometry(&g)) || FAILED(g->Open(&to))) return nullptr;
  to->SetFillMode(D2D1_FILL_MODE_WINDING);
  bool open = false;
  const float *at = p.points;
  D2D1_POINT_2F first{};
  auto start = [&](D2D1_POINT_2F q) {
    to->BeginFigure(q, D2D1_FIGURE_BEGIN_FILLED);
    first = q;
    open = true;
  };
  for (int32_t i = 0; i < p.count; i++) {
    switch (p.verbs[i]) {
      case 0:
        if (open) to->EndFigure(D2D1_FIGURE_END_OPEN);
        start({at[0], at[1]});
        at += 2;
        break;
      case 1:
        if (!open) start(first);
        to->AddLine({at[0], at[1]});
        at += 2;
        break;
      case 2:
        if (!open) start(first);
        to->AddBezier({{at[0], at[1]}, {at[2], at[3]}, {at[4], at[5]}});
        at += 6;
        break;
      default:
        if (open) to->EndFigure(D2D1_FIGURE_END_CLOSED);
        open = false;
    }
  }
  if (open) to->EndFigure(D2D1_FIGURE_END_OPEN);
  return SUCCEEDED(to->Close()) ? g : nullptr;
}
static ComPtr<ID2D1StrokeStyle> style(bool round) {
  static ComPtr<ID2D1StrokeStyle> made = [] {
    ComPtr<ID2D1StrokeStyle> s;
    auto r = D2D1_CAP_STYLE_ROUND;
    factory()->CreateStrokeStyle(D2D1::StrokeStyleProperties(r, r, r, D2D1_LINE_JOIN_ROUND), nullptr, 0, &s);
    return s;
  }();
  return round ? made : nullptr;
}

namespace {
/// Gives back what Direct2D writes in a sink, a verb at a time.
struct Teller : ID2D1SimplifiedGeometrySink {
  hv_path_sink sink;
  void *context;
  Teller(hv_path_sink s, void *c) : sink(s), context(c) {}
  STDMETHODIMP QueryInterface(REFIID, void **out) override {
    *out = nullptr;
    return E_NOINTERFACE;
  }
  STDMETHODIMP_(ULONG) AddRef() override { return 1; }
  STDMETHODIMP_(ULONG) Release() override { return 1; }
  STDMETHODIMP_(void) SetFillMode(D2D1_FILL_MODE) override {}
  STDMETHODIMP_(void) SetSegmentFlags(D2D1_PATH_SEGMENT) override {}
  STDMETHODIMP_(void) BeginFigure(D2D1_POINT_2F p, D2D1_FIGURE_BEGIN) override { sink(context, 0, &p.x); }
  STDMETHODIMP_(void) AddLines(const D2D1_POINT_2F *p, UINT32 n) override {
    for (UINT32 i = 0; i < n; i++) sink(context, 1, &p[i].x);
  }
  STDMETHODIMP_(void) AddBeziers(const D2D1_BEZIER_SEGMENT *b, UINT32 n) override {
    for (UINT32 i = 0; i < n; i++) sink(context, 2, &b[i].point1.x);
  }
  STDMETHODIMP_(void) EndFigure(D2D1_FIGURE_END end) override {
    if (end == D2D1_FIGURE_END_CLOSED) sink(context, 3, nullptr);
  }
  STDMETHODIMP Close() override { return S_OK; }
};
}  // namespace

void hv_path_union(hv_path a, hv_path b, hv_path_sink sink, void *context) {
  auto ga = shape(a), gb = shape(b);
  Teller to(sink, context);
  if (ga && gb) ga->CombineWithGeometry(gb.Get(), D2D1_COMBINE_MODE_UNION, nullptr, 0.05f, &to);
}
void hv_path_widen(hv_path a, float width, bool round, hv_path_sink sink, void *context) {
  auto g = shape(a);
  Teller to(sink, context);
  if (g) g->Widen(width, style(round).Get(), nullptr, 0.05f, &to);
}
bool hv_path_bounds(hv_path a, float *box) {
  auto g = shape(a);
  D2D1_RECT_F r{};
  if (!g || FAILED(g->GetBounds(nullptr, &r)) || r.left > r.right) return false;
  box[0] = r.left, box[1] = r.top, box[2] = r.right, box[3] = r.bottom;
  return true;
}

void hv_draw_fill(hv_path path, uint32_t c) {
  auto g = pen ? shape(path) : nullptr;
  if (g) pen->FillGeometry(g.Get(), brush(c).Get());
}
void hv_draw_stroke(hv_path path, uint32_t c, float width, bool round) {
  auto g = pen ? shape(path) : nullptr;
  if (g) pen->DrawGeometry(g.Get(), brush(c).Get(), width, style(round).Get());
}
void hv_draw_erase(hv_path path, float width) {
  auto g = pen ? shape(path) : nullptr;
  if (!g) return;
  pen->SetPrimitiveBlend(D2D1_PRIMITIVE_BLEND_COPY);
  pen->DrawGeometry(g.Get(), brush(0).Get(), width, style(true).Get());
  pen->SetPrimitiveBlend(D2D1_PRIMITIVE_BLEND_SOURCE_OVER);
}

/// A blur is the one thing here that costs: the last ones are kept, for the many frames in which only the dots of the sphere move.
void hv_draw_shadow(hv_path path, uint32_t c, float blur, float dx, float dy) {
  auto g = pen ? shape(path) : nullptr;
  if (!g || !card.side) return;
  float zoom = std::sqrt(std::abs(now._11 * now._22 - now._12 * now._21));
  D2D1_RECT_F r{};
  if (FAILED(g->GetBounds(now, &r)) || r.left > r.right || r.right - r.left > 8000 || r.bottom - r.top > 8000) return;
  uint64_t key = 14695981039346656037ull;
  auto add = [&](const void *data, size_t size) {
    for (size_t i = 0; i < size; i++) key = (key ^ ((const uint8_t *)data)[i]) * 1099511628211ull;
  };
  int32_t numbers = 0;
  for (int32_t i = 0; i < path.count; i++) numbers += path.verbs[i] == 2 ? 6 : path.verbs[i] < 2 ? 2 : 0;
  add(path.verbs, path.count);
  add(path.points, numbers * sizeof(float));
  add(&c, 4);
  add(&blur, 4);
  add(&now, sizeof now);
  card.turn++;
  Shadow *mine = nullptr;
  for (auto &s : card.shadows) {
    if (s.key == key) mine = &s;
  }
  if (!mine) {
    float sigma = blur * zoom, room = std::ceil(sigma * 3) + 2;
    D2D1_SIZE_U size = {(UINT32)std::ceil(r.right - r.left + 2 * room), (UINT32)std::ceil(r.bottom - r.top + 2 * room)};
    auto to = D2D1::BitmapProperties1(D2D1_BITMAP_OPTIONS_TARGET, D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96, 96);
    ComPtr<ID2D1DeviceContext> side;
    ComPtr<ID2D1Bitmap1> sharp;
    Shadow made;
    made.key = key;
    made.at = {std::floor(r.left - room), std::floor(r.top - room)};
    ComPtr<ID2D1Effect> soft;
    if (FAILED(card.device->CreateDeviceContext(D2D1_DEVICE_CONTEXT_OPTIONS_NONE, side.GetAddressOf())) ||
        FAILED(side->CreateBitmap(size, nullptr, 0, to, &sharp)) || FAILED(side->CreateBitmap(size, nullptr, 0, to, &made.picture)) ||
        FAILED(side->CreateEffect(CLSID_D2D1Shadow, &soft)))
      return;
    ComPtr<ID2D1SolidColorBrush> black;
    side->CreateSolidColorBrush(D2D1::ColorF(0, 0, 0, 1), &black);
    side->SetTarget(sharp.Get());
    side->BeginDraw();
    side->Clear(D2D1::ColorF(0, 0, 0, 0));
    side->SetTransform(now * D2D1::Matrix3x2F::Translation(-made.at.x, -made.at.y));
    side->FillGeometry(g.Get(), black.Get());
    side->SetTransform(D2D1::Matrix3x2F::Identity());
    side->SetTarget(made.picture.Get());
    side->Clear(D2D1::ColorF(0, 0, 0, 0));
    soft->SetInput(0, sharp.Get());
    soft->SetValue(D2D1_SHADOW_PROP_BLUR_STANDARD_DEVIATION, sigma);
    auto k = color(c);
    soft->SetValue(D2D1_SHADOW_PROP_COLOR, D2D1::Vector4F(k.r, k.g, k.b, k.a));
    side->DrawImage(soft.Get());
    if (FAILED(side->EndDraw())) return;
    if (card.shadows.size() >= 8) {
      card.shadows.erase(std::min_element(card.shadows.begin(), card.shadows.end(), [](auto &a, auto &b) { return a.used < b.used; }));
    }
    card.shadows.push_back(made);
    mine = &card.shadows.back();
  }
  mine->used = card.turn;
  pen->SetTransform(base);
  auto size = mine->picture->GetSize();
  D2D1_RECT_F place = {mine->at.x + dx * zoom, mine->at.y + dy * zoom, 0, 0};
  place.right = place.left + size.width;
  place.bottom = place.top + size.height;
  pen->DrawBitmap(mine->picture.Get(), place);
  pen->SetTransform(now * base);
}

void hv_draw_image(const uint8_t *pixels, int32_t width, int32_t height, int32_t stride, float x, float y, float w, float h, float opacity) {
  if (!pen || width <= 0 || height <= 0) return;
  ComPtr<ID2D1Bitmap> image;
  auto kind = D2D1::BitmapProperties(D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED), 96, 96);
  if (FAILED(pen->CreateBitmap({(UINT32)width, (UINT32)height}, pixels, stride, kind, &image))) return;
  pen->DrawBitmap(image.Get(), D2D1::RectF(x, y, x + w, y + h), opacity, D2D1_INTERPOLATION_MODE_HIGH_QUALITY_CUBIC);
}

void hv_group_push(const hv_path *clip, float opacity, const hv_fade *fade) {
  if (!pen) return;
  ComPtr<ID2D1Brush> mask;
  if (fade && fade->count > 0) {
    std::vector<D2D1_GRADIENT_STOP> stops;
    for (int32_t i = 0; i < fade->count; i++) stops.push_back({fade->at[i], D2D1::ColorF(0, 0, 0, fade->alpha[i])});
    ComPtr<ID2D1GradientStopCollection> all;
    pen->CreateGradientStopCollection(stops.data(), (UINT32)stops.size(), &all);
    if (fade->radial) {
      ComPtr<ID2D1RadialGradientBrush> b;
      pen->CreateRadialGradientBrush(D2D1::RadialGradientBrushProperties({fade->x0, fade->y0}, {0, 0}, fade->x1, fade->x1), all.Get(), &b);
      mask = b;
    } else {
      ComPtr<ID2D1LinearGradientBrush> b;
      pen->CreateLinearGradientBrush(D2D1::LinearGradientBrushProperties({fade->x0, fade->y0}, {fade->x1, fade->y1}), all.Get(), &b);
      mask = b;
    }
  }
  auto outline = clip ? shape(*clip) : nullptr;
  auto how = D2D1::LayerParameters1(D2D1::InfiniteRect(), outline.Get(), D2D1_ANTIALIAS_MODE_PER_PRIMITIVE, D2D1::IdentityMatrix(), opacity, mask.Get(),
                                    D2D1_LAYER_OPTIONS1_NONE);
  pen->PushLayer(how, nullptr);
}
void hv_group_pop(void) {
  if (pen) pen->PopLayer();
}

// MARK: words

static std::vector<std::wstring> files;
void hv_fonts_add(const uint16_t *file) { files.push_back((const wchar_t *)file); }

/// Hover's own fonts, then those of Windows.
static ComPtr<IDWriteFontCollection2> fonts() {
  static ComPtr<IDWriteFontCollection2> made = [] {
    ComPtr<IDWriteFontCollection2> all;
    ComPtr<IDWriteFontSetBuilder1> builder;
    ComPtr<IDWriteFontSet> set;
    auto w = writer();
    if (!w || files.empty() || FAILED(((IDWriteFactory5 *)w.Get())->CreateFontSetBuilder(&builder))) return all;
    for (auto &file : files) {
      ComPtr<IDWriteFontFile> f;
      if (SUCCEEDED(w->CreateFontFileReference(file.c_str(), nullptr, &f))) builder->AddFontFile(f.Get());
    }
    if (SUCCEEDED(builder->CreateFontSet(&set))) w->CreateFontCollectionFromFontSet(set.Get(), DWRITE_FONT_FAMILY_MODEL_TYPOGRAPHIC, &all);
    return all;
  }();
  return made;
}
static bool own(const wchar_t *family) {
  UINT32 index;
  BOOL there = FALSE;
  return fonts() && SUCCEEDED(fonts()->FindFamilyName(family, &index, &there)) && there;
}

struct hv_text {
  ComPtr<IDWriteTextLayout4> layout;
  std::vector<std::pair<DWRITE_TEXT_RANGE, uint32_t>> inks;
};

hv_text *hv_text_make(const uint16_t *words, int32_t count, const hv_run *runs, int32_t run_count, float width, float line, int32_t lines, int32_t align) {
  auto w = writer();
  if (!w || run_count <= 0) return nullptr;
  ComPtr<IDWriteTextFormat> format;
  auto family = (const wchar_t *)runs[0].family;
  if (FAILED(((IDWriteFactory *)w.Get())
                 ->CreateTextFormat(family, own(family) ? fonts().Get() : nullptr, DWRITE_FONT_WEIGHT_NORMAL, DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL,
                                    runs[0].size, L"", &format)))
    return nullptr;
  format->SetWordWrapping(width > 0 && lines != 1 ? DWRITE_WORD_WRAPPING_WRAP : DWRITE_WORD_WRAPPING_NO_WRAP);
  format->SetTextAlignment(align == 1 ? DWRITE_TEXT_ALIGNMENT_CENTER : align == 2 ? DWRITE_TEXT_ALIGNMENT_TRAILING : DWRITE_TEXT_ALIGNMENT_LEADING);
  ComPtr<IDWriteTextLayout> plain;
  if (FAILED(w->CreateTextLayout((const wchar_t *)words, count, format.Get(), width > 0 ? width : 100000, 100000, &plain))) return nullptr;
  auto text = new hv_text();
  if (FAILED(plain.As(&text->layout))) {
    delete text;
    return nullptr;
  }
  auto l = text->layout;
  for (int32_t i = 0; i < run_count; i++) {
    auto &r = runs[i];
    DWRITE_TEXT_RANGE range = {(UINT32)r.start, (UINT32)r.count};
    auto name = (const wchar_t *)r.family;
    if (own(name)) l->SetFontCollection(fonts().Get(), range);
    l->SetFontFamilyName(name, range);
    l->SetFontSize(r.size, range);
    // Any weight between two that a variable font has.
    DWRITE_FONT_AXIS_VALUE heavy = {DWRITE_FONT_AXIS_TAG_WEIGHT, r.weight};
    l->SetFontWeight((DWRITE_FONT_WEIGHT)(int)r.weight, range);
    if (own(name)) l->SetFontAxisValues(&heavy, 1, range);
    if (r.oblique) l->SetFontStyle(DWRITE_FONT_STYLE_OBLIQUE, range);
    if (r.underline) l->SetUnderline(TRUE, range);
    text->inks.push_back({range, r.color});
  }
  if (line > 0) {
    // The words in the middle of their line, whatever fonts it mixes.
    DWRITE_LINE_METRICS first{};
    UINT32 n = 0;
    l->GetLineMetrics(&first, 1, &n);
    float base = std::round((line - first.height) / 2 + first.baseline);
    l->SetLineSpacing(DWRITE_LINE_SPACING_METHOD_UNIFORM, line, base);
  }
  if (lines > 0 && width > 0) {
    ComPtr<IDWriteInlineObject> dots;
    w->CreateEllipsisTrimmingSign(format.Get(), &dots);
    DWRITE_TRIMMING how = {DWRITE_TRIMMING_GRANULARITY_CHARACTER, 0, 0};
    l->SetTrimming(&how, dots.Get());
    UINT32 n = 0;
    l->GetLineMetrics((DWRITE_LINE_METRICS *)nullptr, 0, &n);
    std::vector<DWRITE_LINE_METRICS> all(n);
    if (n && SUCCEEDED(l->GetLineMetrics(all.data(), n, &n)) && (int32_t)n > lines) {
      float height = 0;
      for (int32_t i = 0; i < lines; i++) height += all[i].height;
      l->SetMaxHeight(height + 0.5f);
    }
  }
  return text;
}
hv_text_box hv_text_measure(hv_text *t) {
  DWRITE_TEXT_METRICS m{};
  t->layout->GetMetrics(&m);
  DWRITE_LINE_METRICS first{};
  UINT32 n = 0;
  t->layout->GetLineMetrics(&first, 1, &n);
  return {m.widthIncludingTrailingWhitespace, std::min(m.height, t->layout->GetMaxHeight()), first.baseline, (int32_t)m.lineCount};
}
int32_t hv_text_line(hv_text *t, int32_t line) {
  UINT32 n = 0;
  t->layout->GetLineMetrics((DWRITE_LINE_METRICS *)nullptr, 0, &n);
  std::vector<DWRITE_LINE_METRICS> all(n);
  if (line < 0 || line >= (int32_t)n || FAILED(t->layout->GetLineMetrics(all.data(), n, &n))) return 0;
  return (int32_t)all[line].length;
}
void hv_text_caret(hv_text *t, int32_t index, float *x, float *y, float *height) {
  DWRITE_HIT_TEST_METRICS m{};
  t->layout->HitTestTextPosition((UINT32)index, FALSE, x, y, &m);
  *height = m.height;
}
int32_t hv_text_hit(hv_text *t, float x, float y) {
  BOOL after = FALSE, inside = FALSE;
  DWRITE_HIT_TEST_METRICS m{};
  t->layout->HitTestPoint(x, y, &after, &inside, &m);
  return (int32_t)(m.textPosition + (after ? m.length : 0));
}
int32_t hv_text_boxes(hv_text *t, int32_t start, int32_t count, float *boxes, int32_t most) {
  std::vector<DWRITE_HIT_TEST_METRICS> all(most);
  UINT32 n = 0;
  if (FAILED(t->layout->HitTestTextRange(start, count, 0, 0, all.data(), most, &n))) return 0;
  for (UINT32 i = 0; i < n; i++) boxes[i * 4] = all[i].left, boxes[i * 4 + 1] = all[i].top, boxes[i * 4 + 2] = all[i].width, boxes[i * 4 + 3] = all[i].height;
  return (int32_t)n;
}
void hv_text_draw(hv_text *t, float x, float y, float opacity) {
  if (!pen) return;
  ComPtr<ID2D1SolidColorBrush> first;
  for (auto &ink : t->inks) {
    auto b = brush(ink.second, opacity);
    if (!first) first = b;
    t->layout->SetDrawingEffect(b.Get(), ink.first);
  }
  pen->DrawTextLayout({x, y}, t->layout.Get(), first.Get(), (D2D1_DRAW_TEXT_OPTIONS)(D2D1_DRAW_TEXT_OPTIONS_ENABLE_COLOR_FONT | D2D1_DRAW_TEXT_OPTIONS_CLIP));
}
void hv_text_free(hv_text *t) { delete t; }

void hv_frame_wait(void) {
  // Without a display to follow (locked, asleep), DwmFlush comes back at once.
  auto from = GetTickCount64();
  if (FAILED(DwmFlush()) || GetTickCount64() - from < 2) Sleep(15);
}

// Swift only sees whether something was chosen, and not what.
int32_t hv_menu_pick(void *menu, uint32_t flags, int32_t x, int32_t y, void *owner, bool dark) {
  // Windows draws the menus of a program in light colours unless told so, by two entries it gives without a name. Without them, light it is.
  if (HMODULE theme = GetModuleHandleW(L"uxtheme.dll")) {
    auto prefer = (int(WINAPI *)(int))(void *)GetProcAddress(theme, MAKEINTRESOURCEA(135));
    auto flush = (void(WINAPI *)())(void *)GetProcAddress(theme, MAKEINTRESOURCEA(136));
    if (prefer && flush) {
      prefer(dark ? 2 : 3);  // always dark, always light
      flush();
    }
  }
  return (int32_t)TrackPopupMenuEx((HMENU)menu, flags | TPM_RETURNCMD, x, y, (HWND)owner, nullptr);
}
