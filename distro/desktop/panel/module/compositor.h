// SPDX-License-Identifier: MPL-2.0
//
// What KWin can draw behind the panel, and the way the shape of the glass gets there (DSN-079).
#pragma once

#include <QByteArray>
#include <QHash>
#include <QObject>

class QWindow;
struct wl_registry;
struct wl_registry_listener;
struct wl_surface;
struct kinolune_glass_manager_v1;
struct kinolune_glass_v1;
struct ext_background_effect_manager_v1;

class Compositor : public QObject
{
    Q_OBJECT
public:
    static Compositor *self();

    bool hasGlass() const { return m_glass; }
    bool hasBlur() const { return m_blur; }

    // Takes effect with the next frame of the window. Called while the frame is made, from the
    // thread that draws, so the shape and the picture never part.
    void setGlass(QWindow *window, const QByteArray &shape);

Q_SIGNALS:
    void changed();

protected:
    bool eventFilter(QObject *watched, QEvent *event) override;

private:
    Compositor();
    void setBlur(bool blur);
    void forget(QWindow *window);
    static const wl_registry_listener listener;

    wl_registry *m_registry = nullptr;
    kinolune_glass_manager_v1 *m_glass = nullptr;
    ext_background_effect_manager_v1 *m_effects = nullptr;
    uint32_t m_glassName = 0;
    bool m_blur = false;
    QHash<QWindow *, kinolune_glass_v1 *> m_windows;
};
