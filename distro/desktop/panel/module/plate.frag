#version 440
// SPDX-License-Identifier: MPL-2.0
// The plates of the panel: veil, edge with the light from above, shadow. Every colour comes
// premultiplied. What is behind the veil is drawn by KWin.
layout(location = 0) in vec2 place;
layout(location = 0) out vec4 colour;
@UNIFORMS@
#define DROPS 16
#define RECT(i) ubuf.rects[i]
#define RADIUS(i) ubuf.radii[i].xy
#define COUNT int(ubuf.numbers.w)
#define MELT ubuf.numbers.x
#define STRIP ubuf.numbers.yz
@FIELD@
float part(float d)
{
    return clamp(0.5 - d / ubuf.more.x, 0.0, 1.0);
}

void main()
{
    float docked = ubuf.more.y;
    float d = plateField(place);
    float inside = part(d);
    float height = (place.y - ubuf.numbers.y) / (ubuf.numbers.z - ubuf.numbers.y);

    // A shadow 12 down, soft by 16. Over the edge of the window it ends at nothing.
    float s = plateField(place - vec2(0.0, 12.0)) / 16.0;
    float soft = 1.0 / (1.0 + exp(1.7 * s));
    float fade = smoothstep(0.0, 1.0, (place.y - ubuf.numbers.y + 8.0) / 8.0);
    vec4 sum = ubuf.shadow * soft * fade * (1.0 - docked) * (1.0 - inside);

    // The rim of clear glass is thinner: what is behind it comes through there, and the text does not
    // reach it.
    vec4 glass = ubuf.veil * (ubuf.more.z > 0.0 ? 1.0 - 0.5 * exp(min(d, 0.0) / 3.5) * (1.0 - docked) : 1.0);
    vec4 edge = height < 0.4 ? mix(ubuf.edgeTop, ubuf.edgeMiddle, clamp(height / 0.4, 0.0, 1.0))
                             : mix(ubuf.edgeMiddle, ubuf.edgeLow, clamp((height - 0.4) / 0.6, 0.0, 1.0));
    float ring = 1.0 - part(d + 1.0);
    // At the edge of the screen there is one line on top and nothing else.
    float line = 1.0 - clamp(0.5 + (place.y - ubuf.numbers.y - 1.0) / ubuf.more.x, 0.0, 1.0);
    edge = mix(edge * ring, ubuf.edgeMiddle * line, docked);
    glass = edge + glass * (1.0 - edge.a);

    // Clear glass has thickness: light gathers inside of the edge that faces it, and a little on
    // the other side.
    if (ubuf.more.z > 0.0) {
        vec2 n = vec2(dFdx(d), dFdy(d));
        n /= max(length(n), 0.0001);
        float lit = pow(max(dot(n, vec2(-0.32, -0.95)), 0.0), 2.0) + 0.3 * pow(max(dot(n, vec2(0.32, 0.95)), 0.0), 2.0);
        float shine = ubuf.more.z * lit * exp(min(d, 0.0) / 2.6) * (1.0 - docked);
        glass = vec4(shine) + glass * (1.0 - shine);
    }
    sum += glass * inside;
    // One line outside, for the light plate on a white wall.
    sum += ubuf.outline * (part(d - 1.0) - inside) * (1.0 - docked) * (1.0 - sum.a);
    colour = sum * ubuf.more.w;
}
