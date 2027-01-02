// SPDX-License-Identifier: MPL-2.0
//
// The plates of the panel as one field (DSN-079): the distance to the edge, negative inside.
// The same formula as field.glsl, here for what is not drawn: the region of the blur.
#pragma once

#include <QList>
#include <QRect>
#include <QRectF>
#include <QRegion>

#include <algorithm>
#include <cmath>

namespace Kinolune
{
constexpr int Drops = 16; // places in the shaders, the last one for the envelope
constexpr int DropNumbers = 6;

struct Drop {
    float x, y, width, height, left, right; // left, right: radius of the corners there
};

inline float dropField(float px, float py, const Drop &drop)
{
    const float qx = px - drop.x - drop.width / 2, qy = py - drop.y - drop.height / 2;
    const float r = qx < 0 ? drop.left : drop.right;
    const float ex = std::abs(qx) - drop.width / 2 + r, ey = std::abs(qy) - drop.height / 2 + r;
    return std::min(std::max(ex, ey), 0.f) + std::hypot(std::max(ex, 0.f), std::max(ey, 0.f)) - r;
}

struct Field {
    QList<Drop> drops;
    float melt = 0;
    float top = 0, bottom = 0;

    // The plate that would hold all drops: what they may not grow out of while they melt.
    Drop envelope() const
    {
        if (drops.isEmpty()) {
            return {};
        }
        auto left = std::min_element(drops.begin(), drops.end(), [](const Drop &a, const Drop &b) { return a.x < b.x; });
        auto right = std::max_element(drops.begin(), drops.end(), [](const Drop &a, const Drop &b) { return a.x + a.width < b.x + b.width; });
        return {left->x, top, right->x + right->width - left->x, bottom - top, left->left, right->right};
    }

    float at(float x, float y) const { return at(x, y, envelope()); }

    float at(float x, float y, const Drop &around) const
    {
        float d = 100000;
        for (const Drop &drop : drops) {
            const float e = dropField(x, y, drop);
            const float h = melt > 0.01f ? std::max(melt - std::abs(d - e), 0.f) / melt : 0;
            d = std::min(d, e) - h * h * melt / 4;
        }
        return std::max(d, dropField(x, y, around));
    }

    // Whole pixels of the shape. Along a row the field says how far the next edge is at least,
    // so an empty or a full stretch is one step: a few dozen looks for a panel, not 100 000.
    QRegion region(float inset = 0.5f) const
    {
        if (drops.isEmpty()) {
            return {};
        }
        const Drop around = envelope();
        const int first = int(std::floor(around.x)), last = int(std::ceil(around.x + around.width));
        QList<QRect> rects;
        for (int y = int(std::floor(top)); y < int(std::ceil(bottom)); ++y) {
            int start = first;
            bool inside = false;
            for (int x = first; x <= last;) {
                const float d = at(x + 0.5f, y + 0.5f, around) + inset;
                if ((d <= 0) != inside) {
                    if (inside) {
                        rects.append(QRect(start, y, x - start, 1));
                    }
                    inside = !inside;
                    start = x;
                }
                x += std::max(1, int(std::abs(d)) - 1);
            }
            if (inside) {
                rects.append(QRect(start, y, last + 1 - start, 1));
            }
        }
        // Rows one after another, each from left to right: the order QRegion itself keeps.
        QRegion region;
        region.setRects(rects);
        return region;
    }
};
}
