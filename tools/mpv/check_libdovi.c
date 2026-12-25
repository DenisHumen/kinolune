/* SPDX-License-Identifier: MPL-2.0 */
/*
 * Build-time check of the static libdovi (PLAY-014), run by build.sh on
 * targets that can execute on the build host. Round trip through the calls
 * libplacebo makes in pl_hdr_metadata_from_dovi_rpu(): generate profile 5
 * and 8.1 RPUs with known per-scene brightness (L1), write each as an
 * HEVC UNSPEC62 NAL unit, parse it back with dovi_parse_unspec62_nalu() and
 * compare the header profile and L1 values. Then the same RPUs with damaged
 * fields under a right checksum: an abort in the parser fails the build
 * (patches/libdovi/0001, BUG-268).
 */
#include <libdovi/rpu_parser.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>

struct shot { int start, max_pq, avg_pq; };
static const struct shot shots[] = { { 0, 2081, 1229 }, { 3, 3079, 2005 } };

static int check_profile(const char *profile, int want_profile)
{
    char json[1024];
    snprintf(json, sizeof(json),
             "{\"cm_version\":\"V40\",\"profile\":\"%s\",\"length\":6,"
             "\"level6\":{\"max_display_mastering_luminance\":1000,"
             "\"min_display_mastering_luminance\":1,\"max_content_light_level\":1000,"
             "\"max_frame_average_light_level\":400},\"shots\":["
             "{\"start\":%d,\"duration\":3,\"metadata_blocks\":[{\"Level1\":"
             "{\"min_pq\":0,\"max_pq\":%d,\"avg_pq\":%d}}]},"
             "{\"start\":%d,\"duration\":3,\"metadata_blocks\":[{\"Level1\":"
             "{\"min_pq\":0,\"max_pq\":%d,\"avg_pq\":%d}}]}]}",
             profile, shots[0].start, shots[0].max_pq, shots[0].avg_pq,
             shots[1].start, shots[1].max_pq, shots[1].avg_pq);
    const DoviRpuOpaqueList *list = dovi_generate_from_json(json);
    if (!list || list->error || list->len != 6) {
        fprintf(stderr, "check_libdovi: profile %s: generate failed: %s\n", profile,
                list && list->error ? list->error : "no list");
        return 1;
    }
    int bad = 0;
    for (size_t i = 0; i < list->len; i++) {
        const struct shot *s = &shots[i < 3 ? 0 : 1];
        const DoviData *nal = dovi_write_unspec62_nalu(list->list[i]);
        if (!nal || !nal->len) {
            fprintf(stderr, "check_libdovi: profile %s frame %zu: write failed\n", profile, i);
            bad = 1;
            continue;
        }
        DoviRpuOpaque *rpu = dovi_parse_unspec62_nalu(nal->data, nal->len);
        const char *err = rpu ? dovi_rpu_get_error(rpu) : "no rpu";
        const DoviRpuDataHeader *hdr = err ? NULL : dovi_rpu_get_header(rpu);
        const DoviVdrDmData *dm = hdr && hdr->vdr_dm_metadata_present_flag
                                      ? dovi_rpu_get_vdr_dm_data(rpu) : NULL;
        const DoviExtMetadataBlockLevel1 *l1 = dm ? dm->dm_data.level1 : NULL;
        if (err || !hdr || hdr->guessed_profile != want_profile || !l1 ||
            l1->max_pq != s->max_pq || l1->avg_pq != s->avg_pq) {
            fprintf(stderr, "check_libdovi: profile %s frame %zu: %s, profile %d, L1 %d/%d "
                    "(want %d/%d)\n", profile, i, err ? err : "parsed",
                    hdr ? hdr->guessed_profile : -1, l1 ? l1->max_pq : -1,
                    l1 ? l1->avg_pq : -1, s->max_pq, s->avg_pq);
            bad = 1;
        }
        if (dm)
            dovi_rpu_free_vdr_dm_data(dm);
        if (hdr)
            dovi_rpu_free_header(hdr);
        if (rpu)
            dovi_rpu_free(rpu);
        dovi_data_free(nal);
    }
    dovi_rpu_list_free(list);
    if (!bad)
        printf("check_libdovi: ok: profile %s, %zu RPUs, L1 %d/%d then %d/%d\n", profile,
               (size_t)6, shots[0].max_pq, shots[0].avg_pq, shots[1].max_pq, shots[1].avg_pq);
    return bad;
}

static uint32_t next_random(uint32_t *state)
{
    *state = *state * 1664525u + 1013904223u;
    return *state >> 16;
}

/* Emulation prevention off: returns the RPU with its prefix byte 0x19. */
static size_t unescape(const uint8_t *nal, size_t len, uint8_t *out)
{
    size_t n = 0;
    int zeros = 0;
    for (size_t i = 2; i < len; i++) { /* after the 7C 01 header */
        if (zeros >= 2 && nal[i] == 3) {
            zeros = 0;
            continue;
        }
        zeros = nal[i] ? 0 : zeros + 1;
        out[n++] = nal[i];
    }
    return n;
}

/* A new checksum over the fields, then the NAL unit around them. */
static size_t seal(uint8_t *rpu, size_t fields, uint8_t *nal)
{
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 1; i < fields; i++) {
        crc ^= (uint32_t)rpu[i] << 24;
        for (int bit = 0; bit < 8; bit++)
            crc = crc & 0x80000000u ? (crc << 1) ^ 0x04C11DB7u : crc << 1;
    }
    for (int i = 0; i < 4; i++)
        rpu[fields + i] = (uint8_t)(crc >> (24 - 8 * i));
    rpu[fields + 4] = 0x80;
    size_t n = 0;
    int zeros = 0;
    nal[n++] = 0x7C;
    nal[n++] = 0x01;
    for (size_t i = 0; i < fields + 5; i++) {
        if (zeros >= 2 && rpu[i] <= 3) {
            nal[n++] = 3;
            zeros = 0;
        }
        zeros = rpu[i] ? 0 : zeros + 1;
        nal[n++] = rpu[i];
    }
    return n;
}

/* 0 if the parser takes the NAL unit; reads and converts it like a player. */
static int parse(const uint8_t *nal, size_t len)
{
    DoviRpuOpaque *rpu = dovi_parse_unspec62_nalu(nal, len);
    int failed = !rpu || dovi_rpu_get_error(rpu);
    if (!failed) {
        const DoviRpuDataHeader *hdr = dovi_rpu_get_header(rpu);
        const DoviRpuDataMapping *map = dovi_rpu_get_data_mapping(rpu);
        const DoviVdrDmData *dm = dovi_rpu_get_vdr_dm_data(rpu);
        if (dm)
            dovi_rpu_free_vdr_dm_data(dm);
        if (map)
            dovi_rpu_free_data_mapping(map);
        if (hdr)
            dovi_rpu_free_header(hdr);
        dovi_convert_rpu_with_mode(rpu, 2);
        const DoviData *out = dovi_write_unspec62_nalu(rpu);
        if (out)
            dovi_data_free(out);
    }
    if (rpu)
        dovi_rpu_free(rpu);
    return failed;
}

static int check_damaged(const char *profile)
{
    enum { MOST = 2048, RUNS = 100000 };
    static uint8_t whole[MOST], rpu[MOST + 5], nal[2 * MOST];
    char json[512];
    snprintf(json, sizeof(json),
             "{\"cm_version\":\"V40\",\"profile\":\"%s\",\"length\":1,"
             "\"level6\":{\"max_display_mastering_luminance\":1000,"
             "\"min_display_mastering_luminance\":1,\"max_content_light_level\":1000,"
             "\"max_frame_average_light_level\":400},\"shots\":["
             "{\"start\":0,\"duration\":1,\"metadata_blocks\":[]}]}", profile);
    const DoviRpuOpaqueList *list = dovi_generate_from_json(json);
    const DoviData *made = list && !list->error && list->len
                               ? dovi_write_unspec62_nalu(list->list[0]) : NULL;
    size_t len = made && made->len <= MOST ? unescape(made->data, made->len, whole) : 0;
    if (list && list->error)
        fprintf(stderr, "check_libdovi: %s\n", list->error);
    if (made)
        dovi_data_free(made);
    if (list)
        dovi_rpu_list_free(list);
    if (len < 32) {
        fprintf(stderr, "check_libdovi: profile %s: no RPU to damage (%zu bytes)\n", profile, len);
        return 1;
    }
    size_t fields = len - 5; /* without the checksum and the last byte */
    memcpy(rpu, whole, fields);
    if (parse(nal, seal(rpu, fields, nal))) {
        fprintf(stderr, "check_libdovi: profile %s: a whole RPU is refused\n", profile);
        return 1;
    }
    uint32_t state = 268;
    int read = 0;
    for (int run = 0; run < RUNS; run++) {
        size_t left = fields;
        if (next_random(&state) % 4 == 0)
            left -= next_random(&state) % (fields - 25);
        memcpy(rpu, whole, left);
        for (uint32_t flips = 1 + next_random(&state) % 7; flips; flips--)
            rpu[1 + next_random(&state) % (left - 1)] ^= (uint8_t)(1u << next_random(&state) % 8);
        read += !parse(nal, seal(rpu, left, nal));
    }
    printf("check_libdovi: ok: profile %s, %d damaged RPUs, %d of them readable, no abort\n",
           profile, (int)RUNS, read);
    return 0;
}

int main(void)
{
    int bad = check_profile("5", 5);
    bad |= check_profile("8.1", 8);
    bad |= check_damaged("5");
    bad |= check_damaged("8.1");
    return bad;
}
