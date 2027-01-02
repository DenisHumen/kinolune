// SPDX-License-Identifier: MPL-2.0
//
// Clear glass under the plates of the panel (DSN-079): what the blur of KWin cannot do. A window
// says with every frame which shape its plates have (kinolune-glass-v1.xml); this effect takes the
// picture behind them, softens it a little and bends it at the edge. Nothing is drawn for a window
// that did not ask, so without the panel the effect costs nothing.
#pragma once

#include "../field.h"

#include <effect/effect.h>
#include <opengl/glframebuffer.h>
#include <opengl/glshader.h>
#include <opengl/gltexture.h>
#include <scene/backgroundeffectitem.h>

#include <memory>
#include <unordered_map>

struct wl_global;
struct wl_resource;
namespace KWin
{
class SurfaceInterface;
}

namespace Kinolune
{
struct Glass {
    Field field;
    float bend = 0, contrast = 1, brightness = 1, saturation = 1;
};
class GlassSurface;

class GlassEffect : public KWin::Effect
{
    Q_OBJECT
public:
    GlassEffect();
    ~GlassEffect() override;

    static bool supported();
    static bool enabledByDefault();

    void prePaintScreen(KWin::ScreenPrePaintData &data) override;
    bool drawWindow(const KWin::RenderTarget &target, const KWin::RenderViewport &viewport, KWin::EffectWindow *window, int mask,
                    const KWin::Region &deviceRegion, KWin::WindowPaintData &data) override;
    bool isActive() const override;
    bool blocksDirectScanout() const override { return false; }
    int requestedEffectChainPosition() const override { return 21; } // right after blur

    void setGlass(KWin::SurfaceInterface *surface, const Glass &glass);
    void removeGlass(KWin::SurfaceInterface *surface);

private:
    struct Level {
        std::unique_ptr<KWin::GLTexture> texture;
        std::unique_ptr<KWin::GLFramebuffer> framebuffer;
    };
    struct Window {
        Glass glass;
        std::unique_ptr<KWin::BackgroundEffectItem> item;
        std::unordered_map<KWin::RenderView *, std::vector<Level>> levels; // one picture for each screen
    };
    void attach(KWin::EffectWindow *window);
    void draw(const KWin::RenderTarget &target, const KWin::RenderViewport &viewport, KWin::EffectWindow *effectWindow, Window &window,
              const KWin::Region &deviceRegion, float opacity);

    std::unordered_map<KWin::SurfaceInterface *, Glass> m_surfaces;
    std::unordered_map<KWin::EffectWindow *, Window> m_windows;
    std::unique_ptr<KWin::GLShader> m_smaller, m_larger, m_glass;
    KWin::RenderView *m_view = nullptr;
    wl_global *m_global = nullptr;
};
}
