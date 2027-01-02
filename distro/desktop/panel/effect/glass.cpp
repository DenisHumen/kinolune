// SPDX-License-Identifier: MPL-2.0
#include "glass.h"

#include "kinolune-glass-server.h"

#include <core/renderviewport.h>
#include <effect/effecthandler.h>
#include <opengl/eglcontext.h>
#include <opengl/glplatform.h>
#include <opengl/glshadermanager.h>
#include <opengl/glvertexbuffer.h>
#include <wayland/display.h>
#include <wayland/surface.h>
#include <wayland_server.h>

#include <QMatrix4x4>

#include <array>
#include <cstring>

using namespace KWin;

namespace Kinolune
{
// The shape travels with the other state of the surface: it is used in the frame it belongs to.
struct GlassState final : public SurfaceAttachedState<GlassState> {
    std::optional<Glass> glass;
};

class GlassSurface final : public SurfaceExtension<GlassSurface, GlassState>
{
public:
    GlassSurface(GlassEffect *effect, SurfaceInterface *surface)
        : SurfaceExtension(surface)
        , effect(effect)
    {
    }
    ~GlassSurface() override
    {
        if (effect && surface) {
            effect->removeGlass(surface);
        }
    }
    void apply(GlassState *state)
    {
        if (effect && surface && state->glass) {
            effect->setGlass(surface, *state->glass);
        }
    }
    QPointer<GlassEffect> effect;
};

static Glass fromArray(const wl_array *array)
{
    constexpr qsizetype head = 7;
    Glass glass;
    const qsizetype size = qsizetype(array->size / sizeof(float));
    if (size < head) {
        return glass;
    }
    QList<float> numbers(size);
    std::memcpy(numbers.data(), array->data, size_t(size) * sizeof(float));
    // Numbers of another program: nothing endless and nothing larger than any screen.
    for (float &number : numbers) {
        number = std::isfinite(number) ? std::clamp(number, -100000.f, 100000.f) : 0;
    }
    glass.field.melt = std::clamp(numbers[0], 0.f, 200.f);
    glass.field.top = numbers[1];
    glass.field.bottom = std::clamp(numbers[2], numbers[1], numbers[1] + 1000);
    glass.bend = std::clamp(numbers[3], 0.f, 60.f);
    glass.contrast = std::clamp(numbers[4], 0.f, 2.f);
    glass.brightness = std::clamp(numbers[5], 0.f, 2.f);
    glass.saturation = std::clamp(numbers[6], 0.f, 3.f);
    for (qsizetype i = head; i + DropNumbers <= size && glass.field.drops.size() < Drops; i += DropNumbers) {
        glass.field.drops.append({numbers[i], numbers[i + 1], std::max(numbers[i + 2], 0.f), std::max(numbers[i + 3], 0.f), std::max(numbers[i + 4], 0.f), std::max(numbers[i + 5], 0.f)});
    }
    return glass;
}

static const struct kinolune_glass_v1_interface glassRequests = {
    .destroy = [](wl_client *, wl_resource *resource) { wl_resource_destroy(resource); },
    .set_shape =
        [](wl_client *, wl_resource *resource, wl_array *shape) {
            auto glass = static_cast<GlassSurface *>(wl_resource_get_user_data(resource));
            if (glass && glass->surface) {
                glass->pending->glass = fromArray(shape);
            }
        },
};

static const struct kinolune_glass_manager_v1_interface managerRequests = {
    .destroy = [](wl_client *, wl_resource *resource) { wl_resource_destroy(resource); },
    .get_glass =
        [](wl_client *client, wl_resource *manager, uint32_t id, wl_resource *surface) {
            wl_resource *resource = wl_resource_create(client, &kinolune_glass_v1_interface, wl_resource_get_version(manager), id);
            if (!resource) {
                wl_client_post_no_memory(client);
                return;
            }
            auto pointer = static_cast<QPointer<GlassEffect> *>(wl_resource_get_user_data(manager));
            auto glass = *pointer ? new GlassSurface(*pointer, SurfaceInterface::get(surface)) : nullptr;
            wl_resource_set_implementation(resource, &glassRequests, glass, [](wl_resource *resource) {
                delete static_cast<GlassSurface *>(wl_resource_get_user_data(resource));
            });
        },
};

GlassEffect::GlassEffect()
{
    auto load = [](const char *fragment) {
        return ShaderManager::instance()->generateShaderFromFile(ShaderTrait::MapTexture, QStringLiteral(":/kinolune/effect/plain.vert"),
                                                                 QStringLiteral(":/kinolune/effect/") + QLatin1StringView(fragment));
    };
    m_smaller = load("smaller.frag");
    m_larger = load("larger.frag");
    m_glass = load("glass.frag");
    if (!m_smaller || !m_larger || !m_glass) {
        return; // not offered: the panel takes the ordinary blur
    }
    connect(effects, &EffectsHandler::windowAdded, this, &GlassEffect::attach);
    connect(effects, &EffectsHandler::windowDeleted, this, [this](EffectWindow *window) {
        if (auto it = m_windows.find(window); it != m_windows.end()) {
            effects->makeOpenGLContextCurrent();
            m_windows.erase(it);
        }
    });
    connect(effects, &EffectsHandler::viewRemoved, this, [this](RenderView *view) {
        effects->makeOpenGLContextCurrent();
        for (auto &[window, data] : m_windows) {
            data.levels.erase(view);
        }
    });
    m_global = wl_global_create(*waylandServer()->display(), &kinolune_glass_manager_v1_interface, 1, this, [](wl_client *client, void *data, uint32_t version, uint32_t id) {
        wl_resource *resource = wl_resource_create(client, &kinolune_glass_manager_v1_interface, int(version), id);
        if (!resource) {
            wl_client_post_no_memory(client);
            return;
        }
        // The effect may go before the client does.
        wl_resource_set_implementation(resource, &managerRequests, new QPointer<GlassEffect>(static_cast<GlassEffect *>(data)), [](wl_resource *resource) {
            delete static_cast<QPointer<GlassEffect> *>(wl_resource_get_user_data(resource));
        });
    });
}

GlassEffect::~GlassEffect()
{
    if (m_global) {
        wl_global_destroy(m_global);
    }
    effects->makeOpenGLContextCurrent();
    m_windows.clear();
}

bool GlassEffect::supported()
{
    return effects->isOpenGLCompositing() && waylandServer();
}

// Where the blur of KWin is too much, clear glass is too; on the oldest chips that still blur
// the panel stays matte.
bool GlassEffect::enabledByDefault()
{
    const auto context = effects->openglContext();
    if (!context || context->isSoftwareRenderer() || !context->supportsBlits()) {
        return false;
    }
    const GLPlatform *gl = context->glPlatform();
    if (gl->isIntel()) {
        return gl->chipClass() >= Haswell;
    }
    return !gl->isLima() && !gl->isVideoCore4() && !gl->isVideoCore3D() && !(gl->isPanfrost() && gl->chipClass() <= MaliT8XX);
}

bool GlassEffect::isActive() const
{
    return !m_windows.empty() && !effects->isScreenLocked();
}

void GlassEffect::setGlass(SurfaceInterface *surface, const Glass &glass)
{
    if (glass.field.drops.isEmpty()) {
        removeGlass(surface);
        return;
    }
    if (!m_surfaces.contains(surface)) {
        connect(surface, &SurfaceInterface::aboutToBeDestroyed, this, [this, surface] { removeGlass(surface); });
    }
    m_surfaces[surface] = glass;
    if (EffectWindow *window = effects->findWindow(surface)) {
        attach(window);
    }
}

void GlassEffect::removeGlass(SurfaceInterface *surface)
{
    m_surfaces.erase(surface);
    if (EffectWindow *window = effects->findWindow(surface)) {
        if (auto it = m_windows.find(window); it != m_windows.end()) {
            effects->makeOpenGLContextCurrent();
            m_windows.erase(it);
            window->addRepaintFull();
        }
    }
}

void GlassEffect::attach(EffectWindow *effectWindow)
{
    const auto it = m_surfaces.find(effectWindow->surface());
    if (!effectWindow->surface() || it == m_surfaces.end()) {
        return;
    }
    Window &window = m_windows[effectWindow];
    window.glass = it->second;
    if (!window.item) {
        window.item = std::make_unique<BackgroundEffectItem>(effectWindow->windowItem());
        window.item->setPixelsToExpandRepaintsBelowOpaqueRegions(48);
    }
    float left = 1e6, right = -1e6;
    for (const Drop &drop : window.glass.field.drops) {
        left = std::min(left, drop.x);
        right = std::max(right, drop.x + drop.width);
    }
    window.item->setEffectBoundingRect(RectF(left, window.glass.field.top, right - left, window.glass.field.bottom - window.glass.field.top));
}

void GlassEffect::prePaintScreen(ScreenPrePaintData &data)
{
    m_view = data.view;
    effects->prePaintScreen(data);
}

bool GlassEffect::drawWindow(const RenderTarget &target, const RenderViewport &viewport, EffectWindow *window, int mask, const Region &deviceRegion, WindowPaintData &data)
{
    const auto it = m_windows.find(window);
    const bool still = qFuzzyCompare(data.xScale(), 1.0) && qFuzzyCompare(data.yScale(), 1.0) && !data.xTranslation() && !data.yTranslation() && !(mask & PAINT_WINDOW_TRANSFORMED);
    if (it != m_windows.end() && still && !effects->activeFullScreenEffect()) {
        draw(target, viewport, window, it->second, deviceRegion, float(window->opacity() * data.opacity()));
    }
    return effects->drawWindow(target, viewport, window, mask, deviceRegion, data);
}

static QMatrix4x4 matter(const Glass &glass)
{
    const float s = glass.saturation, r = (1 - s) * 0.2126f, g = (1 - s) * 0.7152f, b = (1 - s) * 0.0722f;
    const float c = glass.contrast, l = glass.brightness, t = (1 - c) / 2 * l;
    const QMatrix4x4 saturation(r + s, g, b, 0, r, g + s, b, 0, r, g, b + s, 0, 0, 0, 0, 1);
    return QMatrix4x4(c * l, 0, 0, t, 0, c * l, 0, t, 0, 0, c * l, t, 0, 0, 0, 1) * saturation;
}

void GlassEffect::draw(const RenderTarget &target, const RenderViewport &viewport, EffectWindow *effectWindow, Window &window, const Region &deviceRegion, float opacity)
{
    const Glass &glass = window.glass;
    const QPointF corner = effectWindow->pos();
    float left = 1e6, right = -1e6;
    for (const Drop &drop : glass.field.drops) {
        left = std::min(left, drop.x);
        right = std::max(right, drop.x + drop.width);
    }
    const RectF bounds(corner.x() + left, corner.y() + glass.field.top, right - left, glass.field.bottom - glass.field.top);
    const Rect logical = bounds.roundedOut();
    const Rect device = viewport.mapToDeviceCoordinates(RectF(logical)).rounded();
    if (logical.isEmpty() || device.isEmpty()) {
        return;
    }
    const Region dirty = deviceRegion == Region::infinite() ? Region(device) : (deviceRegion & device);
    if (dirty.isEmpty()) {
        return;
    }

    // The picture in the size of real pixels, then halves of it: two on a usual screen, three on a dense one.
    const QSize size = device.size();
    const size_t halves = viewport.scale() > 1.6 ? 3 : 2;
    const GLenum format = target.texture() ? target.texture()->internalFormat() : GL_RGBA8;
    std::vector<Level> &levels = window.levels[m_view];
    if (levels.size() != halves + 1 || levels[0].texture->size() != size || levels[0].texture->internalFormat() != format) {
        levels.clear();
        for (size_t i = 0; i <= halves; ++i) {
            Level level;
            level.texture = GLTexture::allocate(format, QSize(std::max(1, size.width() >> i), std::max(1, size.height() >> i)));
            if (!level.texture) {
                levels.clear();
                return;
            }
            level.texture->setFilter(GL_LINEAR);
            level.texture->setWrapMode(GL_MIRRORED_REPEAT);
            level.framebuffer = std::make_unique<GLFramebuffer>(level.texture.get());
            if (!level.framebuffer->valid()) {
                levels.clear();
                return;
            }
            levels.push_back(std::move(level));
        }
    }
    if (!levels[0].framebuffer->blitFromRenderTarget(target, viewport, logical, Rect(QPoint(0, 0), size))) {
        return;
    }

    GLVertexBuffer *buffer = GLVertexBuffer::streamingBuffer();
    buffer->reset();
    buffer->setAttribLayout(std::span(GLVertexBuffer::GLVertex2DLayout), sizeof(GLVertex2D));
    const auto rects = dirty.rects();
    const int count = int(rects.size()) * 6;
    const auto map = buffer->map<GLVertex2D>(6 + size_t(count));
    if (!map) {
        return;
    }
    size_t index = 0;
    auto quad = [&](float x0, float y0, float x1, float y1) {
        for (const auto &[x, y] : std::array<std::array<float, 2>, 6>{{{x0, y0}, {x1, y1}, {x0, y1}, {x0, y0}, {x1, y0}, {x1, y1}}}) {
            (*map)[index++] = GLVertex2D{.position = QVector2D(x, y), .texcoord = QVector2D(x / float(size.width()), 1 - y / float(size.height()))};
        }
    };
    quad(0, 0, float(size.width()), float(size.height()));
    for (const Rect &rect : rects) {
        const Rect part = rect.translated(-device.topLeft());
        quad(float(part.left()), float(part.top()), float(part.right()), float(part.bottom()));
    }
    buffer->unmap();
    buffer->bindArrays();

    auto reach = [](const Level &level, float by) {
        return QVector2D(by * 0.5f / float(level.texture->width()), by * 0.5f / float(level.texture->height()));
    };
    constexpr float spread = 1.5f;
    QMatrix4x4 flat;
    flat.ortho(QRectF(QPointF(0, 0), size));
    for (size_t i = 1; i <= halves; ++i) {
        ShaderBinder binder(m_smaller.get());
        m_smaller->setUniform("modelViewProjectionMatrix", flat);
        m_smaller->setUniform("reach", reach(levels[i - 1], spread));
        levels[i - 1].texture->bind();
        GLFramebuffer::pushFramebuffer(levels[i].framebuffer.get());
        buffer->draw(GL_TRIANGLES, 0, 6);
        GLFramebuffer::popFramebuffer();
    }
    for (size_t i = halves; i > 1; --i) {
        ShaderBinder binder(m_larger.get());
        m_larger->setUniform("modelViewProjectionMatrix", flat);
        m_larger->setUniform("reach", reach(levels[i], spread));
        levels[i].texture->bind();
        GLFramebuffer::pushFramebuffer(levels[i - 1].framebuffer.get());
        buffer->draw(GL_TRIANGLES, 0, 6);
        GLFramebuffer::popFramebuffer();
    }

    std::array<float, Drops * 4> boxes{};
    std::array<float, Drops * 2> radii{};
    for (qsizetype i = 0; i < glass.field.drops.size(); ++i) {
        const Drop &drop = glass.field.drops[i];
        std::memcpy(&boxes[size_t(i) * 4], &drop, 4 * sizeof(float));
        std::memcpy(&radii[size_t(i) * 2], &drop.left, 2 * sizeof(float));
    }
    ShaderBinder binder(m_glass.get());
    QMatrix4x4 projection = viewport.projectionMatrix();
    projection.translate(float(device.x()), float(device.y()));
    m_glass->setUniform("modelViewProjectionMatrix", projection);
    m_glass->setUniform("reach", reach(levels[1], spread));
    m_glass->setUniform("count", int(glass.field.drops.size()));
    m_glass->setUniform("melt", glass.field.melt);
    m_glass->setUniform("strip", QVector2D(glass.field.top, glass.field.bottom));
    m_glass->setUniform("origin", QVector2D(float(logical.x() - corner.x()), float(logical.y() - corner.y())));
    m_glass->setUniform("extent", QVector2D(float(logical.width()), float(logical.height())));
    m_glass->setUniform("pixel", float(1 / viewport.scale()));
    m_glass->setUniform("bend", glass.bend);
    m_glass->setUniform("matter", matter(glass));
    m_glass->setUniform("opacity", opacity);
    glUniform4fv(m_glass->uniformLocation("rects"), Drops, boxes.data());
    glUniform2fv(m_glass->uniformLocation("radii"), Drops, radii.data());
    levels[1].texture->bind();
    glEnable(GL_BLEND);
    glBlendFunc(GL_ONE, GL_ONE_MINUS_SRC_ALPHA);
    buffer->draw(GL_TRIANGLES, 6, count);
    glDisable(GL_BLEND);
    buffer->unbindArrays();
}
}

#include "moc_glass.cpp"
