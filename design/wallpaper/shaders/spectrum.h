// SPDX-License-Identifier: MPL-2.0
// The spectral trick. Cycles counts in red, green and blue, but it gives every path one
// moment inside the open shutter and keeps it at each bounce. Nothing moves while our
// shutter is open, so that moment is free: here it is the wavelength. 0 is red, 1 violet.
// Lights are white over the whole shutter, so dispersion is exact at every bounce.
color band(float t)
{
  color c = color(max(1.0 - abs(t - 0.17) / 0.27, 0.0), max(1.0 - abs(t - 0.48) / 0.27, 0.0),
                  max(1.0 - abs(t - 0.80) / 0.27, 0.0));
  c[0] += 0.22 * max(0.0, 1.0 - abs(t - 1.0) / 0.14);
  return c / color(0.2669, 0.2700, 0.2609);
}
