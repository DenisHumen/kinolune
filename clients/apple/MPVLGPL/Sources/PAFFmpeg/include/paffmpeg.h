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

typedef enum { PAFF_VIDEO = 0, PAFF_AUDIO = 1, PAFF_SUBTITLE = 2, PAFF_OTHER = 3, PAFF_FONT = 4 } PAFFKind;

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
    /// Degrees to turn the picture by before it is shown, counterclockwise,
    /// -180 to 180: a phone stores a film shot upright lying on its side.
    int rotation;
    /// Frames of two half-frames taken one after the other (DVD, TV).
    bool interlaced;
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
    /// Dolby Vision profile 7 in two tracks (Blu-ray, some MP4): this one is
    /// the enhancement layer, not a picture of its own …
    bool is_enhancement;
    /// … and this one the base layer; the RPUs come in `enhancement_stream`.
    bool has_enhancement_stream;
    int enhancement_stream;

    // Audio.
    int sample_rate;
    int channels;
    /// E-AC-3 with Dolby Atmos (JOC).
    bool atmos;
    /// Sound objects of a lossless track (TrueHD with Dolby Atmos, DTS:X):
    /// decoding keeps the channels and drops the objects.
    bool lossless_objects;

    // Subtitles: pictures (PGS, VobSub) rather than text.
    bool bitmap;
    /// ASS or SSA: `extradata` is the script header.
    bool styled;

    // PAFF_FONT, a font attached to the file: `title` is its file name and
    // `extradata` the font itself.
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
/// Chapters of the file. `title` may be NULL and is valid while open; times
/// are microseconds from the start of the file.
int paff_chapter_count(const PAFFInput *input);
bool paff_chapter(const PAFFInput *input, int index, int64_t *start_us, int64_t *end_us, const char **title);
/// Packets of other streams are skipped by the demuxer.
void paff_enable(PAFFInput *input, int stream, bool enabled);

/// The next packet; its data lives until the next call. PAFF_OK, PAFF_EOF
/// or a negative FFmpeg error.
int paff_read(PAFFInput *input, PAFFPacket *out);
/// Moves to the last key frame at or before `position_us`.
int paff_seek(PAFFInput *input, int64_t position_us);
/// Where the last packet of `stream` at or before `position_us` starts, from
/// the index of the file (Matroska cues, known after a seek), or PAFF_NOPTS.
int64_t paff_indexed_start(PAFFInput *input, int stream, int64_t position_us);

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

/// Subtitles as a picture: BGRA with premultiplied alpha, on a canvas.
typedef struct {
    int canvas_width, canvas_height;
    /// Empty (`width` 0): nothing is shown.
    int x, y, width, height;
    uint8_t *bgra; // width × 4 bytes a row; release with paff_free
    /// Microseconds; `end_us` is PAFF_NOPTS when the next picture ends it.
    int64_t start_us, end_us;
} PAFFSubtitlePicture;

/// Decodes a packet of picture subtitles (PGS, VobSub, DVB): PAFF_OK with a
/// picture, maybe an empty one, or PAFF_AGAIN.
int paff_decoder_subtitle_picture(PAFFDecoder *decoder, const PAFFPacket *packet, PAFFSubtitlePicture *out);

// MARK: Styled subtitles (libass, inside our libmpv)

typedef struct PAFFStyled PAFFStyled;

/// `header`: the script header (`extradata` of the stream). NULL without
/// memory. All calls of one renderer come from one thread.
PAFFStyled *paff_styled_open(const uint8_t *header, int size);
void paff_styled_close(PAFFStyled *styled);
/// Fonts of the file, before the first paff_styled_picture.
void paff_styled_add_font(PAFFStyled *styled, const char *name, const uint8_t *data, int size);
/// Whether fonts that the file lacks come from the system (default: yes).
void paff_styled_system_fonts(PAFFStyled *styled, bool on);
/// Whether the film is in BT.709. Scripts say what they were made for, and
/// most, also those that say nothing, mean BT.601: their colours then change
/// as in mpv and VSFilter, so that signs match the picture.
void paff_styled_bt709(PAFFStyled *styled, bool video_is_bt709);
/// A Matroska packet of the stream; the same one twice is taken once.
void paff_styled_add(PAFFStyled *styled, const uint8_t *data, int size, int64_t start_us, int64_t duration_us);
/// Draws the lines of `at_us` for a picture shown at `width` × `height`
/// whose own size is `video_width` × `video_height`. PAFF_OK with a picture,
/// PAFF_AGAIN if it is the one drawn last.
int paff_styled_picture(PAFFStyled *styled, int64_t at_us, int width, int height, int video_width, int video_height,
                        PAFFSubtitlePicture *out);
void paff_free(void *pointer);

// MARK: Dolby Vision profile 7 (libdovi, inside our libmpv)

/// The enhancement layer an RPU was made for: a MEL has no picture data and
/// nothing is lost without it, a FEL has.
typedef enum { PAFF_EL_NONE = 0, PAFF_EL_MEL = 1, PAFF_EL_FEL = 2 } PAFFEnhancement;

/// Rewrites the RPU NAL unit (type 62, without a length or start code) of a
/// profile 7 picture for profile 8.1. A NAL unit to free with paff_free, or
/// NULL: the RPU is damaged or of another profile.
uint8_t *paff_dovi_rpu_to_p81(const uint8_t *nal, int size, int *out_size, PAFFEnhancement *enhancement);

/// Copies an HEVC access unit with `length_size`-byte lengths without its
/// enhancement layer (NAL type 63, nuh_layer_id > 0) and RPU. `out` needs
/// `size` bytes. Tells where the RPU is in `data` (`rpu_size` 0: there is
/// none). `false`: the lengths do not add up, and the rest was copied as is.
bool paff_dovi_base_layer(const uint8_t *data, int size, int length_size, uint8_t *out, int *out_size,
                          int *rpu_offset, int *rpu_size);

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
