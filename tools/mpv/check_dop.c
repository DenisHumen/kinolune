// SPDX-License-Identifier: MPL-2.0
// The DoP silence of our patch 0010 (MUS-010): `audio/out/dop.h` of the patched
// mpv, with samples made here. Run by lib/mpv.sh on native targets:
//   cc -I <mpv source> check_dop.c && ./a.out

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "audio/out/dop.h"

#define CHECK(x) do { if (!(x)) { \
    fprintf(stderr, "check_dop: line %d: %s\n", __LINE__, #x); exit(1); } } while (0)

enum { FRAMES = 256 };

// Interleaved or planar, whole numbers or floats.
struct sound {
    uint32_t ints[2][FRAMES * 2];
    void *planes[2];
    struct dop_buffer b;
};

static struct dop_buffer *make(struct sound *s, int planar, int is_float)
{
    memset(s, 0, sizeof(*s));
    s->planes[0] = s->ints[0];
    s->planes[1] = s->ints[1];
    s->b = (struct dop_buffer){s->planes, planar ? 2 : 1, planar ? 1 : 2, is_float};
    return &s->b;
}

static void put(struct dop_buffer *b, int frame, uint32_t marker, uint32_t bits)
{
    for (int c = 0; c < 2; c++)
        dop_set(b, b->num_planes == 2 ? c : 0,
                b->num_planes == 2 ? frame : frame * 2 + c,
                marker << 24 | (bits + c) << 8);
}

// A frame's marker, after its bits were compared.
static uint32_t look(struct dop_buffer *b, int frame, uint32_t bits)
{
    for (int c = 0; c < 2; c++) {
        uint32_t v = dop_get(b, b->num_planes == 2 ? c : 0,
                             b->num_planes == 2 ? frame : frame * 2 + c);
        CHECK((v >> 8 & 0xffff) == (bits == 0x6969 ? bits : bits + c));
    }
    return dop_marker(b, frame);
}

static void music_then_silence_then_music(int planar, int is_float)
{
    struct sound s;
    struct dop_buffer *b = make(&s, planar, is_float);
    // Two pieces that both begin with 0x05 and have an odd length.
    for (int f = 0; f < 101; f++)
        put(b, f, f % 2 ? 0xfa : 0x05, 0x1230 + f);
    for (int f = 0; f < 77; f++)
        put(b, 140 + f, f % 2 ? 0xfa : 0x05, 0x8120 + f);

    struct dop_state st = {0};
    CHECK(dop_detect(&st, b, 101));
    st.active = true;
    dop_pass(&st, b, 0, 101);
    dop_silence(&st, b, 101, 39);
    dop_pass(&st, b, 140, 77);

    for (int f = 0; f < 217; f++) {
        uint32_t bits = f < 101 ? 0x1230 + f : f < 140 ? 0x6969 : 0x8120 + f - 140;
        CHECK(look(b, f, bits) == (f % 2 ? 0xfa : 0x05));
    }
}

static void other_music_is_left_alone(void)
{
    struct sound s;
    struct dop_state st = {0}, on = {.active = true};
    struct dop_buffer *b = make(&s, 0, 0);
    CHECK(!dop_detect(&on, b, FRAMES)); // zeros
    uint32_t seed = 1;
    for (int i = 0; i < FRAMES * 2; i++)
        s.ints[0][i] = (seed = seed * 1664525 + 1013904223) << 8;
    CHECK(!dop_detect(&on, b, FRAMES));
    // The markers of one channel only, markers that do not alternate, and
    // more than 24 bits.
    for (int f = 0; f < FRAMES; f++)
        put(b, f, f % 2 ? 0xfa : 0x05, f);
    CHECK(dop_detect(&st, b, FRAMES));
    s.ints[0][11] ^= 1u << 24;
    CHECK(!dop_detect(&st, b, FRAMES));
    s.ints[0][11] ^= 1u << 24 | 1;
    CHECK(!dop_detect(&st, b, FRAMES));
    for (int f = 0; f < FRAMES; f++)
        put(b, f, 0x05, f);
    CHECK(!dop_detect(&on, b, FRAMES));
}

static void a_short_piece_goes_on_as_before(void)
{
    struct sound s;
    struct dop_buffer *b = make(&s, 0, 0);
    for (int f = 0; f < 3; f++)
        put(b, f, f % 2 ? 0x05 : 0xfa, f);
    CHECK(!dop_detect(&(struct dop_state){0}, b, 3));
    CHECK(dop_detect(&(struct dop_state){.active = true}, b, 3));
}

int main(void)
{
    for (int i = 0; i < 4; i++)
        music_then_silence_then_music(i & 1, i >> 1);
    other_music_is_left_alone();
    a_short_piece_goes_on_as_before();
    puts("DoP silence and markers: ok");
    return 0;
}
