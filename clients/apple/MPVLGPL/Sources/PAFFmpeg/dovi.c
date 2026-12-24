// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-007: Dolby Vision profile 7 as profile 8.1. libdovi (MIT, the
// crate dolby_vision) is part of our libmpv, which exports it on Apple as it
// does libass; its header is not in the framework, so the few functions used
// here are declared by hand, as in libdovi/rpu_parser.h of libdovi 3.4.0
// (LIBDOVI_VERSION in tools/mpv/versions.sh). The tests read a profile, MEL
// and FEL through DoviRpuDataHeader: a changed layout fails them.

#include "paffmpeg.h"

#include <stdlib.h>
#include <string.h>

typedef struct DoviRpuOpaque DoviRpuOpaque;

typedef struct {
    const uint8_t *data;
    size_t len;
} DoviData;

/// The head of the struct: the rest is not read, and libdovi allocates it.
typedef struct {
    uint8_t guessed_profile;
    const char *el_type; // "MEL", "FEL"; NULL if not profile 7
} DoviRpuDataHeader;

extern DoviRpuOpaque *dovi_parse_unspec62_nalu(const uint8_t *buf, size_t len);
extern void dovi_rpu_free(DoviRpuOpaque *rpu);
extern const DoviRpuDataHeader *dovi_rpu_get_header(const DoviRpuOpaque *rpu);
extern void dovi_rpu_free_header(const DoviRpuDataHeader *header);
extern int32_t dovi_convert_rpu_with_mode(DoviRpuOpaque *rpu, uint8_t mode);
extern const DoviData *dovi_write_unspec62_nalu(DoviRpuOpaque *rpu);
extern void dovi_data_free(const DoviData *data);

/// "Profile 8.1; the mapping of a FEL, made for both layers, is dropped."
enum { TO_PROFILE_81 = 2 };

enum { NAL_RPU = 62, NAL_EL = 63 };
/// Real ones have a few hundred bytes.
#define RPU_LIMIT (64 * 1024)

/// CRC-32/MPEG-2, the one of an RPU.
static uint32_t crc32_mpeg2(const uint8_t *data, size_t size) {
    uint32_t crc = 0xFFFFFFFFu;
    for (size_t i = 0; i < size; i++) {
        crc ^= (uint32_t)data[i] << 24;
        for (int bit = 0; bit < 8; bit++) crc = crc & 0x80000000u ? crc << 1 ^ 0x04C11DB7u : crc << 1;
    }
    return crc;
}

/// Whether an RPU NAL unit arrived whole. Our patched libdovi compares the
/// checksum before it reads the fields too (BUG-268); a libmpv built without
/// that patch does not, and what is damaged never gets there.
static bool rpu_is_whole(const uint8_t *nal, int size) {
    if (size < 25 || size > RPU_LIMIT || (nal[0] >> 1 & 0x3F) != NAL_RPU || nal[2] != 0x19) return false;
    uint8_t *raw = malloc((size_t)size);
    if (!raw) return false;
    size_t count = 0;
    int zeros = 0;
    // From the prefix byte on, without emulation prevention.
    for (int i = 2; i < size; i++) {
        if (zeros >= 2 && nal[i] == 3) {
            zeros = 0;
            continue;
        }
        zeros = nal[i] ? 0 : zeros + 1;
        raw[count++] = nal[i];
    }
    while (count && !raw[count - 1]) count--;
    bool whole = false;
    if (count >= 7 && raw[count - 1] == 0x80) {
        const uint8_t *sum = raw + count - 5;
        uint32_t stored = (uint32_t)sum[0] << 24 | (uint32_t)sum[1] << 16 | (uint32_t)sum[2] << 8 | sum[3];
        // The prefix, the checksum and the last byte are not summed.
        whole = crc32_mpeg2(raw + 1, count - 6) == stored;
    }
    free(raw);
    return whole;
}

uint8_t *paff_dovi_rpu_to_p81(const uint8_t *nal, int size, int *out_size, PAFFEnhancement *enhancement) {
    *out_size = 0;
    *enhancement = PAFF_EL_NONE;
    if (!nal || !rpu_is_whole(nal, size)) return NULL;
    DoviRpuOpaque *rpu = dovi_parse_unspec62_nalu(nal, (size_t)size);
    if (!rpu) return NULL;
    uint8_t *out = NULL;
    // NULL if the RPU could not be read.
    const DoviRpuDataHeader *header = dovi_rpu_get_header(rpu);
    // 8: an RPU somebody converted before. Others do not belong to HDR10.
    bool fits = header && (header->guessed_profile == 7 || header->guessed_profile == 8);
    if (fits && header->el_type) {
        *enhancement = strcmp(header->el_type, "FEL") == 0 ? PAFF_EL_FEL : PAFF_EL_MEL;
    }
    if (header) dovi_rpu_free_header(header);
    if (fits && dovi_convert_rpu_with_mode(rpu, TO_PROFILE_81) == 0) {
        const DoviData *data = dovi_write_unspec62_nalu(rpu);
        if (data) {
            if (data->data && data->len > 2 && data->len <= RPU_LIMIT * 2 && (out = malloc(data->len))) {
                memcpy(out, data->data, data->len);
                *out_size = (int)data->len;
            }
            dovi_data_free(data);
        }
    }
    dovi_rpu_free(rpu);
    return out;
}

bool paff_dovi_base_layer(const uint8_t *data, int size, int length_size, uint8_t *out, int *out_size,
                          int *rpu_offset, int *rpu_size) {
    int at = 0, written = 0;
    *rpu_offset = *rpu_size = 0;
    bool whole = length_size >= 1 && length_size <= 4;
    while (whole && at < size) {
        uint32_t length = 0;
        if (size - at < length_size) {
            whole = false;
            break;
        }
        for (int i = 0; i < length_size; i++) length = length << 8 | data[at + i];
        if (length > (uint32_t)(size - at - length_size)) {
            whole = false;
            break;
        }
        const uint8_t *nal = data + at + length_size;
        int total = length_size + (int)length;
        int type = length ? nal[0] >> 1 & 0x3F : -1;
        int layer = length > 1 ? (nal[0] & 1) << 5 | nal[1] >> 3 : 0;
        if (type == NAL_RPU) {
            if (!*rpu_size) {
                *rpu_offset = at + length_size;
                *rpu_size = (int)length;
            }
        } else if (type != NAL_EL && layer == 0) {
            memmove(out + written, data + at, (size_t)total);
            written += total;
        }
        at += total;
    }
    // Broken in the middle: the decoder gets the rest as it came.
    if (!whole) {
        memmove(out + written, data + at, (size_t)(size - at));
        written += size - at;
    }
    *out_size = written;
    return whole;
}
