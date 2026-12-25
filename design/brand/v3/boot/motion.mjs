// SPDX-License-Identifier: MPL-2.0
//
// The moon while Kinolune OS starts (DIST-043), «the phases»: the numbers of the motion.
// Light is born at the inner side of the crescent, floods its body, flashes through the play
// button and leaves over the outer edge; meanwhile the glass sways by a few degrees and floats
// by two pixels. After LOOP seconds everything stands as at the start, so the loop has no seam.
// The form, the material and the studio are those of the logo (../src/poses.mjs).

import { style } from '../src/poses.mjs';

/** Seconds of one loop. */
export const LOOP = 8;
/** Width of the moon on a screen of 1080 lines, and the picture around it: the glow needs room. */
export const MOON = 200;
export const CANVAS = 256;

/** Smooth monotone curve through [time, value] points, still at both ends. */
export function curve(pts) {
  const n = pts.length;
  const d = pts.slice(1).map(([t, v], i) => (v - pts[i][1]) / (t - pts[i][0]));
  const m = pts.map((_, i) => (i === 0 || i === n - 1 || d[i - 1] * d[i] <= 0 ? 0 : (2 * d[i - 1] * d[i]) / (d[i - 1] + d[i])));
  return (x) => {
    let i = 0;
    while (i < n - 2 && x > pts[i + 1][0]) i++;
    const h = pts[i + 1][0] - pts[i][0], s = (x - pts[i][0]) / h;
    return (1 + 2 * s) * (1 - s) ** 2 * pts[i][1] + s * (1 - s) ** 2 * h * m[i]
      + s * s * (3 - 2 * s) * pts[i + 1][1] + s * s * (s - 1) * h * m[i + 1];
  };
}

// Where the light behind the glass stands (radians) and how strong it is. At -1.05 and at 1.2
// it does not reach the eye: that is where the loop closes.
const angle = curve([[0, -1.05], [1.3, -0.56], [2.6, -0.4], [3.6, -0.21], [4.3, 0], [5.1, 0.22], [6.4, 0.52], [8, 1.2]]);
const power = curve([[0, 0], [1.1, 2.7], [2.6, 3.1], [4.2, 2.3], [5.2, 2.9], [6.4, 2.4], [8, 0]]);

/** Uniforms of glass.frag at `t` seconds of the loop. */
export function pose(t) {
  const s = (at) => Math.sin(((t - at) / LOOP) * 2 * Math.PI);
  return {
    ...style(230),
    fit: CANVAS / MOON,
    yaw: 0.2 * s(1.5), pitch: 0.06 * s(-0.8),
    centre: [-0.05, -0.02 + 0.02 * s(0)],
    beam: [angle(t), power(t)],
  };
}

/** The rest: the logo as it is drawn everywhere. Shutdown, small screens, the last picture. */
export const REST = 2.6;
