// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005: what our own Apple engine needs of FFmpeg — a demuxer, the
// decoders VideoToolbox and AVFoundation do not have, and text subtitles —
// behind plain C types. FFmpeg's headers (and with them the struct layouts
// of one exact build) stay inside paffmpeg.c.
#ifndef PAFFMPEG_H
#define PAFFMPEG_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// "No timestamp".
#define PAFF_NOPTS INT64_MIN
/// Results of paff_read: 0 is a packet.
#define PAFF_OK 0
#define PAFF_EOF 1
/// Nothing more from the decoder until the next packet.
#define PAFF_AGAIN 2

typedef struct PAFFInput PAFFInput;
typedef struct PAFFDecoder PAFFDecoder;

typedef int (*PAFFRead)(void *opaque, uint8_t *buffer, int size);
typedef int64_t (*PAFFSeek)(void *opaque, int64_t offset, int whence);

typedef enum { PAFF_VIDEO = 0, PAFF_AUDIO = 1, PAFF_SUBTITLE = 2, PAFF_OTHER = 3 } PAFFKind;

typedef struct {
    int index;
    PAFFKind kind;
    /// Codec name of FFmpeg ("hevc", "eac3", "subrip"); valid while open.
    const char *codec;
    const char *title;    // or NULL
    const char *language; // or NULL
    bool is_default;
    bool is_forced;
    /// Cover art and other still pictures: not a video track.
    bool attached_picture;
    const uint8_t *extradata;
    int extradata_size;
    int64_t bit_rate;

    // Video.
    int width, height;
    int sar_num, sar_den;
    double fps;
    /// Bits per component and chroma: 420, 422, 444; 0 if unknown.
    int bit_depth;
    int chroma;
    int profile;
    /// ISO/IEC 23091-2 code points; 2 is unspecified.
    int color_primaries, color_transfer, color_matrix;
    bool full_range;
    /// mdcv box body (24 bytes) and clli box body (4 bytes), if known.
    bool has_mastering;
    uint8_t mastering[24];
    bool has_light_level;
    uint8_t light_level[4];
    /// DOVIDecoderConfigurationRecord (dvcC/dvvC box body), if any.
    bool has_dovi;
    uint8_t dovi[24];
    int dovi_profile;

    // Audio.
    int sample_rate;
    int channels;
    /// E-AC-3 with Dolby Atmos (JOC).
    bool atmos;

    // Subtitles: pictures (PGS, VobSub) rather than text.
    bool bitmap;
} PAFFStream;

typedef struct {
    int stream;
    /// Microseconds from the start of the file; PAFF_NOPTS if unknown.
    int64_t pts_us, dts_us, duration_us;
    bool keyframe;
    const uint8_t *data;
    int size;
} PAFFPacket;

/// Opens a file through callbacks (`read` == NULL: FFmpeg opens `url`
/// itself) and reads its headers. On failure returns NULL and writes the
/// reason into `error`.
PAFFInput *paff_open(const char *url, void *opaque, PAFFRead read, PAFFSeek seek, char *error, size_t error_size);
/// Makes a blocking call of this input fail soon; any thread.
void paff_interrupt(PAFFInput *input);
void paff_close(PAFFInput *input);

const char *paff_container(const PAFFInput *input);
int64_t paff_duration_us(const PAFFInput *input);
int64_t paff_bit_rate(const PAFFInput *input);
int paff_stream_count(const PAFFInput *input);
bool paff_stream(const PAFFInput *input, int index, PAFFStream *out);
/// Packets of other streams are skipped by the demuxer.
void paff_enable(PAFFInput *input, int stream, bool enabled);

/// The next packet; its data lives until the next call. PAFF_OK, PAFF_EOF
/// or a negative FFmpeg error.
int paff_read(PAFFInput *input, PAFFPacket *out);
/// Moves to the last key frame at or before `position_us`.
int paff_seek(PAFFInput *input, int64_t position_us);

/// Decodes packets of one stream without the hardware.
PAFFDecoder *paff_decoder_open(PAFFInput *input, int stream, char *error, size_t error_size);
void paff_decoder_close(PAFFDecoder *decoder);
void paff_decoder_flush(PAFFDecoder *decoder);
/// `packet` NULL: the end of the stream.
int paff_decoder_send(PAFFDecoder *decoder, const PAFFPacket *packet);

typedef struct {
    int64_t pts_us;
    int width, height;
    /// The frame has more than 8 bits: ask for P010, not NV12.
    bool deep;
    int color_primaries, color_transfer, color_matrix;
    bool full_range;
} PAFFPicture;

/// The next decoded picture (PAFF_OK or PAFF_AGAIN/PAFF_EOF).
int paff_decoder_picture(PAFFDecoder *decoder, PAFFPicture *out);
/// Copies the picture into a bi-planar 4:2:0 buffer: NV12, or P010.
int paff_decoder_copy_picture(PAFFDecoder *decoder, uint8_t *luma, int luma_stride, uint8_t *chroma, int chroma_stride);

typedef struct {
    int64_t pts_us;
    int sample_rate;
    int channels;
    /// Speaker bits, WAVEFORMATEXTENSIBLE order (as in Core Audio).
    uint32_t channel_mask;
    int frames;
    /// Interleaved 32-bit float; lives until the next call.
    const float *samples;
} PAFFSound;

/// The next decoded sound (PAFF_OK or PAFF_AGAIN/PAFF_EOF).
int paff_decoder_sound(PAFFDecoder *decoder, PAFFSound *out);

/// Decodes a text subtitle packet: a string to free with paff_free, or
/// NULL (nothing to show, or pictures). ASS markup is removed.
char *paff_decoder_text(PAFFDecoder *decoder, const PAFFPacket *packet, int64_t *duration_us);
void paff_free(void *pointer);

/// "avcodec 63.1.102" for the statistics.
const char *paff_version(void);

/// Rewrites Annex B (start codes) into 4-byte lengths, what VideoToolbox
/// reads. `out` needs `size` + 4 × NAL units bytes; `size` × 2 + 8 is always
/// enough. Returns the length, or -1 when `capacity` is too small.
int paff_annexb_to_lengths(const uint8_t *data, int size, uint8_t *out, int capacity);
bool paff_is_annexb(const uint8_t *data, int size);

#ifdef __cplusplus
}
#endif
#endif
