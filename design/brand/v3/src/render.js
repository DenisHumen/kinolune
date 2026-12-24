// SPDX-License-Identifier: MPL-2.0
//
// Kinolune logo v3 (DSN-058): draws one still of the glass logo in a browser (WebGL 2).
// Loaded by scripts/brand-render-v3.mjs; not shipped with any product.

const VERT = '#version 300 es\nin vec2 a;void main(){gl_Position=vec4(a,0.,1.);}';
const TILE = 256; // small tiles keep one draw call short

export async function createRenderer() {
  const [glassSrc, postSrc] = await Promise.all(['glass.frag', 'post.frag'].map(async (f) => (await fetch(`/${f}`)).text()));
  const canvas = document.createElement('canvas');
  const gl = canvas.getContext('webgl2', { antialias: false, premultipliedAlpha: true, preserveDrawingBuffer: true, alpha: true });
  if (!gl || !gl.getExtension('EXT_color_buffer_float') || !gl.getExtension('EXT_float_blend')) throw new Error('needs WebGL 2 with float targets');
  gl.getExtension('OES_texture_float_linear');
  const compile = (type, src) => {
    const s = gl.createShader(type);
    gl.shaderSource(s, src);
    gl.compileShader(s);
    if (!gl.getShaderParameter(s, gl.COMPILE_STATUS)) throw new Error(gl.getShaderInfoLog(s));
    return s;
  };
  const program = (frag) => {
    const p = gl.createProgram();
    gl.attachShader(p, compile(gl.VERTEX_SHADER, VERT));
    gl.attachShader(p, compile(gl.FRAGMENT_SHADER, frag));
    gl.bindAttribLocation(p, 0, 'a');
    gl.linkProgram(p);
    if (!gl.getProgramParameter(p, gl.LINK_STATUS)) throw new Error(gl.getProgramInfoLog(p));
    const u = new Proxy({}, { get: (_, k) => gl.getUniformLocation(p, k) });
    return { p, u };
  };
  const main = program(glassSrc);
  const post = program(postSrc);
  gl.bindBuffer(gl.ARRAY_BUFFER, gl.createBuffer());
  gl.bufferData(gl.ARRAY_BUFFER, new Float32Array([-1, -1, 3, -1, -1, 3]), gl.STATIC_DRAW);
  gl.enableVertexAttribArray(0);
  gl.vertexAttribPointer(0, 2, gl.FLOAT, false, 0, 0);

  const target = (s) => {
    const t = gl.createTexture();
    gl.bindTexture(gl.TEXTURE_2D, t);
    gl.texImage2D(gl.TEXTURE_2D, 0, gl.RGBA32F, s, s, 0, gl.RGBA, gl.FLOAT, null);
    for (const [k, v] of [['MIN_FILTER', 'LINEAR'], ['MAG_FILTER', 'LINEAR'], ['WRAP_S', 'CLAMP_TO_EDGE'], ['WRAP_T', 'CLAMP_TO_EDGE']]) gl.texParameteri(gl.TEXTURE_2D, gl[`TEXTURE_${k}`], gl[v]);
    const f = gl.createFramebuffer();
    gl.bindFramebuffer(gl.FRAMEBUFFER, f);
    gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, t, 0);
    gl.clearColor(0, 0, 0, 0);
    gl.clear(gl.COLOR_BUFFER_BIT);
    return { t, f, s, free: () => { gl.deleteTexture(t); gl.deleteFramebuffer(f); } };
  };
  const draw = () => gl.drawArrays(gl.TRIANGLES, 0, 3);
  // Low-discrepancy sub-pixel positions (R2 sequence).
  const r2 = (i) => [(0.5 + i * 0.7548776662466927) % 1, (0.5 + i * 0.5698402909980532) % 1];

  /** Straight-alpha RGBA pixels, top row first. */
  return async function render(o, size, passes) {
    const acc = target(size);
    for (const i of [1, 0]) { // no picture of the last pass may stay bound
      gl.activeTexture(gl.TEXTURE0 + i);
      gl.bindTexture(gl.TEXTURE_2D, null);
    }
    const { u } = main;
    gl.useProgram(main.p);
    const [cy, sy, cp, sp, cr, sr] = [Math.cos(o.yaw), Math.sin(o.yaw), Math.cos(o.pitch), Math.sin(o.pitch), Math.cos(o.roll), Math.sin(o.roll)];
    gl.uniform2f(u.uRes, size, size);
    gl.uniform1f(u.uFit, o.fit);
    gl.uniform2fv(u.uCentre, o.centre);
    // Columns of Rz(roll)·Rx(pitch)·Ry(yaw), world to object.
    gl.uniformMatrix3fv(u.uRot, false, [
      cr * cy + sr * sp * sy, -sr * cy + cr * sp * sy, cp * sy,
      sr * cp, cr * cp, -sp,
      -cr * sy + sr * sp * cy, sr * sy + cr * sp * cy, cp * cy,
    ]);
    gl.uniform3fv(u.uHole, o.hole);
    gl.uniform4fv(u.uPlay, o.play);
    gl.uniform2fv(u.uDepth, o.depth);
    gl.uniform2fv(u.uBeam, o.beam);
    gl.uniform4fv(u.uLight, o.light);
    gl.uniform2fv(u.uFill, o.fill);
    for (const [k, v] of Object.entries({ uTip: o.tip, uMelt: o.melt, uSpread: o.spread, uWide: o.wide, uRim: o.rim, uRimW: o.rimW, uBody: o.body, uOpacity: o.opacity, uTint: o.tint })) gl.uniform1f(u[k], v);
    gl.uniform1i(u.uGrey, o.grey ? 1 : 0);
    gl.uniform1i(u.uPart, o.part);
    gl.bindFramebuffer(gl.FRAMEBUFFER, acc.f);
    gl.viewport(0, 0, size, size);
    gl.enable(gl.BLEND);
    gl.blendFunc(gl.ONE, gl.ONE);
    gl.enable(gl.SCISSOR_TEST);
    for (let i = 0; i < passes; i++) {
      gl.uniform2fv(u.uJit, r2(i));
      gl.uniform1f(u.uSeed, i);
      for (let y = 0; y < size; y += TILE) {
        for (let x = 0; x < size; x += TILE) {
          gl.scissor(x, y, TILE, TILE);
          draw();
        }
        gl.flush();
      }
      gl.finish();
      if (i % 4 === 3) await new Promise((r) => setTimeout(r)); // leave the machine some air
    }
    gl.disable(gl.SCISSOR_TEST);
    gl.disable(gl.BLEND);

    const q = Math.min(512, size);
    const [a, b] = [target(q), target(q)];
    const pass = (to, s, step, cut, gain, mode, from) => {
      gl.useProgram(post.p);
      gl.bindFramebuffer(gl.FRAMEBUFFER, to);
      gl.viewport(0, 0, s, s);
      gl.uniform2f(post.u.uRes, s, s);
      gl.uniform2fv(post.u.uStep, step);
      gl.uniform1f(post.u.uCut, cut);
      gl.uniform1f(post.u.uGain, gain);
      gl.uniform1f(post.u.uBloom, o.bloom);
      gl.uniform1i(post.u.uMode, mode);
      from.forEach((t, i) => {
        gl.activeTexture(gl.TEXTURE0 + i);
        gl.bindTexture(gl.TEXTURE_2D, t);
        gl.uniform1i(post.u[i ? 'uB' : 'uA'], i);
      });
      draw();
    };
    const step = 1 / 512; // one texel: a wider step leaves a comb
    pass(a.f, q, [step, 0], 0.32, 1 / passes, 0, [acc.t]);
    pass(b.f, q, [0, step], 0, 1, 0, [a.t]);
    const out = target(size);
    pass(out.f, size, [0, 0], 0, 1 / passes, 1, [acc.t, b.t]);
    const px = new Float32Array(size * size * 4);
    gl.readPixels(0, 0, size, size, gl.RGBA, gl.FLOAT, px);
    [acc, a, b, out].forEach((t) => t.free());
    // Premultiplied -> straight alpha, flipped, with half a level of noise against bands.
    const img = new Uint8ClampedArray(px.length);
    let seed = 1;
    for (let y = 0; y < size; y++) {
      for (let x = 0; x < size; x++) {
        const i = ((size - 1 - y) * size + x) * 4, j = (y * size + x) * 4;
        seed = (seed * 48271) % 2147483647;
        const al = px[i + 3], noise = seed / 2147483647 - 0.5;
        if (al < 1 / 512) continue;
        for (let k = 0; k < 3; k++) img[j + k] = (px[i + k] / al) * 255 + noise;
        img[j + 3] = al * 255 + noise;
      }
    }
    return img;
  };
}
