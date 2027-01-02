// SPDX-License-Identifier: MPL-2.0
#include "compositor.h"

#include "ext-background-effect-client.h"
#include "kinolune-glass-client.h"

#include <QEvent>
#include <QGuiApplication>
#include <QPlatformSurfaceEvent>
#include <QWindow>
#include <qpa/qplatformnativeinterface.h>

#include <cstring>

const wl_registry_listener Compositor::listener = {
    .global =
        [](void *data, wl_registry *registry, uint32_t name, const char *interface, uint32_t) {
            auto self = static_cast<Compositor *>(data);
            if (!std::strcmp(interface, kinolune_glass_manager_v1_interface.name)) {
                self->m_glass = static_cast<kinolune_glass_manager_v1 *>(wl_registry_bind(registry, name, &kinolune_glass_manager_v1_interface, 1));
                self->m_glassName = name;
                Q_EMIT self->changed();
            } else if (!std::strcmp(interface, ext_background_effect_manager_v1_interface.name)) {
                static const ext_background_effect_manager_v1_listener effects = {
                    .capabilities =
                        [](void *data, ext_background_effect_manager_v1 *, uint32_t flags) {
                            static_cast<Compositor *>(data)->setBlur(flags & EXT_BACKGROUND_EFFECT_MANAGER_V1_CAPABILITY_BLUR);
                        },
                };
                self->m_effects =
                    static_cast<ext_background_effect_manager_v1 *>(wl_registry_bind(registry, name, &ext_background_effect_manager_v1_interface, 1));
                ext_background_effect_manager_v1_add_listener(self->m_effects, &effects, self);
            }
        },
    .global_remove =
        [](void *data, wl_registry *, uint32_t name) {
            auto self = static_cast<Compositor *>(data);
            if (self->m_glass && name == self->m_glassName) {
                // The effect was switched off: its objects are empty, the panel goes back to blur.
                for (kinolune_glass_v1 *glass : std::as_const(self->m_windows)) {
                    kinolune_glass_v1_destroy(glass);
                }
                self->m_windows.clear();
                kinolune_glass_manager_v1_destroy(self->m_glass);
                self->m_glass = nullptr;
                Q_EMIT self->changed();
            }
        },
};

Compositor *Compositor::self()
{
    // Lives as long as the program: the thread that draws may still ask at the very end.
    static auto compositor = new Compositor;
    return compositor;
}

Compositor::Compositor()
{
    if (auto wayland = qGuiApp->nativeInterface<QNativeInterface::QWaylandApplication>()) {
        m_registry = wl_display_get_registry(wayland->display());
        wl_registry_add_listener(m_registry, &listener, this);
    }
}

void Compositor::setBlur(bool blur)
{
    if (m_blur != blur) {
        m_blur = blur;
        Q_EMIT changed();
    }
}

void Compositor::setGlass(QWindow *window, const QByteArray &shape)
{
    if (!m_glass || !window->handle()) {
        return;
    }
    kinolune_glass_v1 *&glass = m_windows[window];
    if (!glass) {
        auto surface = static_cast<wl_surface *>(qGuiApp->platformNativeInterface()->nativeResourceForWindow("surface", window));
        if (!surface || shape.isEmpty()) {
            m_windows.remove(window);
            return;
        }
        glass = kinolune_glass_manager_v1_get_glass(m_glass, surface);
        // moveToThread is not needed: the main thread waits while the frame is synchronised.
        window->installEventFilter(this);
    }
    wl_array numbers;
    numbers.size = numbers.alloc = size_t(shape.size());
    numbers.data = const_cast<char *>(shape.constData());
    kinolune_glass_v1_set_shape(glass, &numbers);
}

void Compositor::forget(QWindow *window)
{
    if (kinolune_glass_v1 *glass = m_windows.take(window)) {
        kinolune_glass_v1_destroy(glass);
    }
}

bool Compositor::eventFilter(QObject *watched, QEvent *event)
{
    if (event->type() == QEvent::PlatformSurface
        && static_cast<QPlatformSurfaceEvent *>(event)->surfaceEventType() == QPlatformSurfaceEvent::SurfaceAboutToBeDestroyed) {
        forget(static_cast<QWindow *>(watched));
    }
    return false;
}
