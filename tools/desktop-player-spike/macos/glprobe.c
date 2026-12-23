// SPDX-License-Identifier: MPL-2.0
// PLAY-DSK-011: what the texture path costs on a Mac, without a window or sound:
// the render API of libmpv in a CGL context, as media_kit_video draws.
//   glprobe CLIP HWDEC WIDTH HEIGHT SECONDS [PICTURE.raw]
// PICTURE.raw is the last frame in RGBA, for a comparison of two builds.
#include <OpenGL/OpenGL.h>
#include <OpenGL/gl3.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>
#include <unistd.h>
#include <mpv/client.h>
#include <mpv/render_gl.h>
static void *gpa(void *c, const char *n) { static void *h; if (!h) h = dlopen("/System/Library/Frameworks/OpenGL.framework/OpenGL", RTLD_LAZY); return dlsym(h, n); }
static double cpu(void) { struct rusage r; getrusage(RUSAGE_SELF, &r); return r.ru_utime.tv_sec + r.ru_utime.tv_usec/1e6 + r.ru_stime.tv_sec + r.ru_stime.tv_usec/1e6; }
static double now(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return t.tv_sec + t.tv_nsec/1e9; }
int main(int c, char **a) {
  int w = atoi(a[3]), h = atoi(a[4]); double secs = atof(a[5]);
  CGLPixelFormatAttribute at[] = {kCGLPFAOpenGLProfile, (CGLPixelFormatAttribute)kCGLOGLPVersion_3_2_Core, kCGLPFAAccelerated, kCGLPFAAllowOfflineRenderers, 0};
  CGLPixelFormatObj pf; GLint n; CGLContextObj x;
  if (CGLChoosePixelFormat(at, &pf, &n) || CGLCreateContext(pf, NULL, &x)) return puts("no GL"), 1;
  CGLSetCurrentContext(x);
  GLuint t, f; glGenTextures(1, &t); glBindTexture(GL_TEXTURE_2D, t); glTexImage2D(GL_TEXTURE_2D, 0, GL_RGBA8, w, h, 0, GL_RGBA, GL_UNSIGNED_BYTE, NULL);
  glGenFramebuffers(1, &f); glBindFramebuffer(GL_FRAMEBUFFER, f); glFramebufferTexture2D(GL_FRAMEBUFFER, GL_COLOR_ATTACHMENT0, GL_TEXTURE_2D, t, 0);
  mpv_handle *m = mpv_create();
  mpv_set_option_string(m, "vo", "libmpv"); mpv_set_option_string(m, "ao", "null"); mpv_set_option_string(m, "hwdec", a[2]);
  mpv_set_option_string(m, "config", "no"); mpv_set_option_string(m, "osd-level", "0"); mpv_set_option_string(m, "dither-depth", "no");
  if (mpv_initialize(m) < 0) return puts("init"), 1;
  mpv_request_log_messages(m, "warn");
  mpv_opengl_init_params ip = {gpa, NULL}; mpv_render_context *r;
  mpv_render_param rp[] = {{MPV_RENDER_PARAM_API_TYPE, MPV_RENDER_API_TYPE_OPENGL}, {MPV_RENDER_PARAM_OPENGL_INIT_PARAMS, &ip}, {0}};
  if (mpv_render_context_create(&r, m, rp) < 0) return puts("render"), 1;
  const char *cmd[] = {"loadfile", a[1], NULL}; mpv_command(m, cmd);
  double t0 = now(), c0 = 0, m0 = 0; int frames = 0; GLenum e = 0;
  while (now() - t0 < secs + 2) {
    if (!m0 && now() - t0 > 2) { m0 = now(); c0 = cpu(); frames = 0; }
    mpv_event *ev; while ((ev = mpv_wait_event(m, 0))->event_id) if (ev->event_id == MPV_EVENT_LOG_MESSAGE) { mpv_event_log_message *l = ev->data; printf("[%s] %s", l->prefix, l->text); }
    if (mpv_render_context_update(r) & MPV_RENDER_UPDATE_FRAME) {
      mpv_opengl_fbo fb = {f, w, h, 0}; int block = 0;
      mpv_render_param p[] = {{MPV_RENDER_PARAM_OPENGL_FBO, &fb}, {MPV_RENDER_PARAM_BLOCK_FOR_TARGET_TIME, &block}, {0}};
      mpv_render_context_render(r, p); glFlush(); frames++; if (!e) e = glGetError();
    }
    usleep(2000);
  }
  double dt = now() - m0, dc = cpu() - c0;
  char *hw = mpv_get_property_string(m, "hwdec-current"), *px = mpv_get_property_string(m, "video-params/pixelformat"), *hp = mpv_get_property_string(m, "video-params/hw-pixelformat"), *dr = mpv_get_property_string(m, "frame-drop-count");
  printf("hwdec %s px %s hw %s frames/s %.1f cpu %.1f%% drops %s gl %x\n", hw, px, hp, frames/dt, 100*dc/dt, dr, e);
  if (c > 6) { char *b = malloc(w*h*4); glBindFramebuffer(GL_FRAMEBUFFER, f); glReadPixels(0,0,w,h,GL_RGBA,GL_UNSIGNED_BYTE,b); FILE *o = fopen(a[6],"wb"); fwrite(b,4,w*h,o); fclose(o); }
  mpv_render_context_free(r); mpv_terminate_destroy(m); return 0;
}
