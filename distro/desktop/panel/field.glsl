// SPDX-License-Identifier: MPL-2.0
// The plates as one field, like drops of metal that flow into one another: the distance to the
// edge, negative inside. The same as field.h; RECT, RADIUS, COUNT and MELT come from the shader
// that takes this in. After the last drop stands the envelope of them all.
float dropField(vec2 p, vec4 rect, vec2 radius)
{
    vec2 q = p - rect.xy - rect.zw * 0.5;
    float r = q.x < 0.0 ? radius.x : radius.y;
    vec2 e = abs(q) - rect.zw * 0.5 + r;
    return min(max(e.x, e.y), 0.0) + length(max(e, vec2(0.0))) - r;
}

float plateField(vec2 p)
{
    float d = 100000.0;
    for (int i = 0; i < DROPS - 1; ++i) {
        if (i < COUNT) {
            float e = dropField(p, RECT(i), RADIUS(i));
            float h = MELT > 0.01 ? max(MELT - abs(d - e), 0.0) / MELT : 0.0;
            d = min(d, e) - h * h * MELT * 0.25;
        }
    }
    // Two drops that meet swell; the envelope keeps the edges and the outer corners in place.
    return max(d, dropField(p, RECT(COUNT), RADIUS(COUNT)));
}
