// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-010: styled ASS subtitles for our own engine. libass is part of
// our libmpv, which exports it on Apple; its headers are not in the
// framework, so the few functions used here are declared by hand, as in
// ass/ass.h of libass 0.17 (a stable C ABI).

#include "paffmpeg.h"

#include <stdarg.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#include <libavutil/mem.h>

typedef struct ass_library ASS_Library;
typedef struct ass_renderer ASS_Renderer;
typedef struct ass_track ASS_Track;

typedef struct ass_image {
    int w, h;              // a bitmap of coverage
    int stride;            // the last row may be only `w` bytes
    unsigned char *bitmap;
    uint32_t color;        // RGBA, the A is transparency
    int dst_x, dst_y;
    struct ass_image *next;
    int type;
} ASS_Image;

extern ASS_Library *ass_library_init(void);
extern void ass_library_done(ASS_Library *library);
extern void ass_set_message_cb(ASS_Library *library, void (*cb)(int, const char *, va_list, void *), void *data);
extern void ass_add_font(ASS_Library *library, const char *name, const char *data, int size);
extern ASS_Renderer *ass_renderer_init(ASS_Library *library);
extern void ass_renderer_done(ASS_Renderer *renderer);
extern void ass_set_frame_size(ASS_Renderer *renderer, int w, int h);
extern void ass_set_storage_size(ASS_Renderer *renderer, int w, int h);
extern void ass_set_fonts(ASS_Renderer *renderer, const char *font, const char *family, int provider, const char *config, int update);
extern ASS_Image *ass_render_frame(ASS_Renderer *renderer, ASS_Track *track, long long now, int *change);
extern ASS_Track *ass_new_track(ASS_Library *library);
extern void ass_free_track(ASS_Track *track);
extern void ass_process_codec_private(ASS_Track *track, const char *data, int size);
extern void ass_process_chunk(ASS_Track *track, const char *data, int size, long long start, long long duration);

enum { PROVIDER_NONE = 0, PROVIDER_AUTODETECT = 1 };

struct PAFFStyled {
    ASS_Library *library;
    ASS_Renderer *renderer;
    ASS_Track *track;
    bool system_fonts, has_fonts;
    bool made_for_601, mangle;
    int width, height, video_width, video_height;
};

static void quiet(int level, const char *format, va_list arguments, void *data) {
    (void)level, (void)format, (void)arguments, (void)data;
}

/// "YCbCr Matrix: TV.601" in the header; without the line it is BT.601 too.
static bool made_for_601(const char *header, size_t size) {
    static const char key[] = "YCbCr Matrix:";
    for (size_t i = 0; i + sizeof key - 1 <= size; i++) {
        if (memcmp(header + i, key, sizeof key - 1)) continue;
        for (i += sizeof key - 1; i < size && header[i] != '\n'; i++) {
            if (i + 3 <= size && !memcmp(header + i, "601", 3)) return true;
        }
        return false;
    }
    return true;
}

static uint32_t channel(double v) {
    return v <= 0 ? 0 : v >= 255 ? 255 : (uint32_t)(v + 0.5);
}

/// The colour as it looks when written with BT.601 and read with BT.709.
static uint32_t mangled(uint32_t c) {
    double r = c >> 24, g = c >> 16 & 0xFF, b = c >> 8 & 0xFF;
    double y = 0.299 * r + 0.587 * g + 0.114 * b, cb = (b - y) / 1.772, cr = (r - y) / 1.402;
    return channel(y + 1.5748 * cr) << 24 | channel(y - 0.1873 * cb - 0.4681 * cr) << 16
        | channel(y + 1.8556 * cb) << 8 | (c & 0xFF);
}

PAFFStyled *paff_styled_open(const uint8_t *header, int size) {
    PAFFStyled *s = calloc(1, sizeof *s);
    if (!s) return NULL;
    s->system_fonts = true;
    s->library = ass_library_init();
    if (s->library) {
        ass_set_message_cb(s->library, quiet, NULL);
        s->renderer = ass_renderer_init(s->library);
        s->track = ass_new_track(s->library);
    }
    if (!s->renderer || !s->track) {
        paff_styled_close(s);
        return NULL;
    }
    s->made_for_601 = !header || size <= 0 || made_for_601((const char *)header, (size_t)size);
    if (header && size > 0) ass_process_codec_private(s->track, (const char *)header, size);
    return s;
}

void paff_styled_close(PAFFStyled *s) {
    if (!s) return;
    if (s->track) ass_free_track(s->track);
    if (s->renderer) ass_renderer_done(s->renderer);
    if (s->library) ass_library_done(s->library);
    free(s);
}

void paff_styled_add_font(PAFFStyled *s, const char *name, const uint8_t *data, int size) {
    ass_add_font(s->library, name, (const char *)data, size);
}

void paff_styled_system_fonts(PAFFStyled *s, bool on) {
    s->system_fonts = on;
}

void paff_styled_bt709(PAFFStyled *s, bool video_is_bt709) {
    s->mangle = video_is_bt709 && s->made_for_601;
}

void paff_styled_add(PAFFStyled *s, const uint8_t *data, int size, int64_t start_us, int64_t duration_us) {
    ass_process_chunk(s->track, (const char *)data, size, (start_us + 500) / 1000, (duration_us + 500) / 1000);
}

/// `images` over each other in one premultiplied BGRA picture.
static int blend(const ASS_Image *images, bool mangle, PAFFSubtitlePicture *out) {
    int left = INT32_MAX, top = INT32_MAX, right = 0, bottom = 0;
    for (const ASS_Image *i = images; i; i = i->next) {
        if (i->w <= 0 || i->h <= 0) continue;
        if (i->dst_x < left) left = i->dst_x;
        if (i->dst_y < top) top = i->dst_y;
        if (i->dst_x + i->w > right) right = i->dst_x + i->w;
        if (i->dst_y + i->h > bottom) bottom = i->dst_y + i->h;
    }
    if (right <= left || bottom <= top) return PAFF_OK;
    out->x = left;
    out->y = top;
    out->width = right - left;
    out->height = bottom - top;
    out->bgra = av_calloc((size_t)out->width * (size_t)out->height, 4);
    if (!out->bgra) return -1;
    for (const ASS_Image *i = images; i; i = i->next) {
        uint32_t color = mangle ? mangled(i->color) : i->color;
        uint32_t red = color >> 24, green = color >> 16 & 0xFF, blue = color >> 8 & 0xFF, opacity = 255 - (color & 0xFF);
        if (!opacity) continue;
        for (int y = 0; y < i->h; y++) {
            const unsigned char *from = i->bitmap + (ptrdiff_t)y * i->stride;
            uint8_t *to = out->bgra + ((ptrdiff_t)(i->dst_y - top + y) * out->width + (i->dst_x - left)) * 4;
            for (int x = 0; x < i->w; x++, to += 4) {
                uint32_t a = from[x] * opacity;                   // of 255 × 255
                if (!a) continue;
                uint32_t rest = 255 * 255 - a;
                to[0] = (uint8_t)((blue * a + to[0] * rest + 32512) / 65025);
                to[1] = (uint8_t)((green * a + to[1] * rest + 32512) / 65025);
                to[2] = (uint8_t)((red * a + to[2] * rest + 32512) / 65025);
                to[3] = (uint8_t)((255 * a + to[3] * rest + 32512) / 65025);
            }
        }
    }
    return PAFF_OK;
}

int paff_styled_picture(PAFFStyled *s, int64_t at_us, int width, int height, int video_width, int video_height,
                        PAFFSubtitlePicture *out) {
    memset(out, 0, sizeof *out);
    if (width <= 0 || height <= 0) return PAFF_AGAIN;
    if (!s->has_fonts) {
        ass_set_fonts(s->renderer, NULL, "sans-serif", s->system_fonts ? PROVIDER_AUTODETECT : PROVIDER_NONE, NULL, 1);
        s->has_fonts = true;
    }
    if (s->width != width || s->height != height || s->video_width != video_width || s->video_height != video_height) {
        ass_set_frame_size(s->renderer, width, height);
        ass_set_storage_size(s->renderer, video_width, video_height);
        s->width = width;
        s->height = height;
        s->video_width = video_width;
        s->video_height = video_height;
    }
    int change = 0;
    const ASS_Image *images = ass_render_frame(s->renderer, s->track, at_us / 1000, &change);
    if (!change) return PAFF_AGAIN;
    out->canvas_width = width;
    out->canvas_height = height;
    out->start_us = at_us;
    out->end_us = PAFF_NOPTS;
    return blend(images, s->mangle, out);
}
