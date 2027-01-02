// SPDX-License-Identifier: MPL-2.0
layout(std140, binding = 0) uniform Buffer {
    mat4 matrix;
    vec4 rects[16];
    vec4 radii[16];
    vec4 veil;
    vec4 edgeTop;
    vec4 edgeMiddle;
    vec4 edgeLow;
    vec4 outline;
    vec4 shadow;
    vec4 numbers; // melt, top, bottom, number of drops
    vec4 more;    // size of a real pixel, docked, shine, opacity
} ubuf;
