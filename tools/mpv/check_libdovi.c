/* SPDX-License-Identifier: MPL-2.0 */
/*
 * Build-time check of the static libdovi (PLAY-014), run by build.sh on
 * targets that can execute on the build host. Round trip through the calls
 * libplacebo makes in pl_hdr_metadata_from_dovi_rpu(): generate profile 5
 * and 8.1 RPUs with known per-scene brightness (L1), write each as an
 * HEVC UNSPEC62 NAL unit, parse it back with dovi_parse_unspec62_nalu() and
 * compare the header profile and L1 values.
 */
#include <libdovi/rpu_parser.h>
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

int main(void)
{
    int bad = check_profile("5", 5);
    bad |= check_profile("8.1", 8);
    return bad;
}
