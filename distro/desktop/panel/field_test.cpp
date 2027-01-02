// SPDX-License-Identifier: MPL-2.0
//
// The shape of the plates without a screen: whole, divided, half way, and that the region of the
// blur is the same shape pixel by pixel. Run in distro/Containerfile.
#include "field.h"

#include <QElapsedTimer>

#include <cstdio>

using namespace Kinolune;
static int failed = 0;
static void check(bool right, const char *what)
{
    if (!right) {
        std::printf("FAIL: %s\n", what);
        failed = 1;
    }
}

static void same(const Field &field, int width, const char *what)
{
    const QRegion region = field.region();
    int wrong = 0;
    for (int y = -4; y < 60; ++y) {
        for (int x = -12; x < width + 12; ++x) {
            wrong += region.contains(QPoint(x, y)) != (field.at(x + 0.5f, y + 0.5f) <= -0.5f);
        }
    }
    if (wrong) {
        std::printf("FAIL: %s: %d pixels of the region are not the shape\n", what, wrong);
        failed = 1;
    }
}

int main()
{
    // One plate of three drops that overlap by 32: no seam, no bulge, corners of 20.
    Field whole{{{0, 0, 300, 56, 20, 0}, {236, 0, 400, 56, 0, 0}, {572, 0, 428, 56, 0, 20}}, 0, 0, 56};
    check(whole.at(268, 28) <= -27.9f, "a seam in the middle of a whole plate");
    check(whole.at(268, 0.5f) < 0 && whole.at(268, -0.5f) > 0, "the upper edge is not straight over a seam");
    check(whole.at(1, 1) > 0 && whole.at(6.5f, 6.5f) < 0, "the corner has not the radius of 20");
    same(whole, 1000, "whole plate");
    whole.melt = 28;
    check(whole.at(268, -0.5f) > 0, "the plate swells over its strip while it melts");
    same(whole, 1000, "whole plate that melts");
    // Two drops with the same left end, as menu and film have.
    Field twins{{{0, 0, 120, 56, 24, 0}, {0, 0, 400, 56, 24, 24}}, 44, 0, 56};
    check(twins.at(-0.5f, 28) > 0 && twins.at(1, 1) > 0, "the end swells where two drops share it");
    same(twins, 400, "drops with one end");

    Field islands{{{0, 0, 56, 56, 28, 28}, {64, 0, 300, 56, 28, 28}, {700, 0, 300, 56, 28, 28}}, 0, 0, 56};
    check(islands.at(60, 28) > 3.9f, "two islands at rest touch");
    same(islands, 1000, "islands");
    islands.melt = 28;
    check(islands.at(60, 28) < 0 && islands.at(60, 2) > 0, "drops 8 apart have no neck while they melt");
    same(islands, 1000, "islands with necks");
    check(Field().region().isEmpty(), "nothing has a region");

    QElapsedTimer timer;
    timer.start();
    for (int i = 0; i < 200; ++i) {
        islands.melt = 28 + i * 0.001f;
        islands.region();
    }
    const double each = timer.nsecsElapsed() / 200e6;
    std::printf("region of one frame: %.3f ms\n", each);
    check(each < 4, "the region of one frame takes longer than 4 ms");
    return failed;
}
