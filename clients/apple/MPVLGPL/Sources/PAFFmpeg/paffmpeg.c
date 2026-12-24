// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-005: see paffmpeg.h.

#include "paffmpeg.h"

#include <math.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avstring.h>
#include <libavutil/channel_layout.h>
#include <libavutil/display.h>
#include <libavutil/dovi_meta.h>
#include <libavutil/imgutils.h>
#include <libavutil/mastering_display_metadata.h>
#include <libavutil/opt.h>
#include <libavutil/pixdesc.h>
#include <libswresample/swresample.h>
#include <libswscale/swscale.h>

#define IO_BUFFER (64 * 1024)

static const AVRational microseconds = {1, 1000000};

struct PAFFInput {
    AVFormatContext *format;
    AVIOContext *io;
    AVPacket *packet;
    int64_t start_us;
    atomic_bool interrupted;
};

struct PAFFDecoder {
    AVCodecContext *codec;
    AVFrame *frame;
    AVPacket *packet;
    struct SwsContext *scale;
    struct SwrContext *resample;
    // What `resample` was made for.
    AVChannelLayout in_layout;
    int in_rate, in_format;
    uint32_t out_mask;
    float *samples;
    int samples_capacity; // frames × channels
};

static void fail(char *out, size_t size, const char *what, int code) {
    if (!out || !size) return;
    char reason[AV_ERROR_MAX_STRING_SIZE] = "";
    av_strerror(code, reason, sizeof reason);
    snprintf(out, size, "%s: %s", what, reason);
}

static int on_interrupt(void *opaque) {
    return atomic_load(&((PAFFInput *)opaque)->interrupted);
}

// MARK: Input

PAFFInput *paff_open(const char *url, void *opaque, PAFFRead read, PAFFSeek seek, char *error, size_t error_size) {
    PAFFInput *in = calloc(1, sizeof *in);
    if (!in) return NULL;
    atomic_init(&in->interrupted, false);
    av_log_set_level(AV_LOG_ERROR);
    in->format = avformat_alloc_context();
    in->packet = av_packet_alloc();
    int code = AVERROR(ENOMEM);
    if (!in->format || !in->packet) goto failed;
    in->format->interrupt_callback = (AVIOInterruptCB){on_interrupt, in};
    if (read) {
        uint8_t *buffer = av_malloc(IO_BUFFER);
        if (!buffer) goto failed;
        in->io = avio_alloc_context(buffer, IO_BUFFER, 0, opaque, read, NULL, seek);
        if (!in->io) {
            av_free(buffer);
            goto failed;
        }
        in->format->pb = in->io;
        in->format->flags |= AVFMT_FLAG_CUSTOM_IO;
    }
    code = avformat_open_input(&in->format, url, NULL, NULL);
    if (code < 0) goto failed;
    code = avformat_find_stream_info(in->format, NULL);
    if (code < 0) goto failed;
    if (in->format->start_time != AV_NOPTS_VALUE) {
        in->start_us = in->format->start_time;
    }
    for (unsigned i = 0; i < in->format->nb_streams; i++) {
        in->format->streams[i]->discard = AVDISCARD_ALL;
    }
    return in;
failed:
    fail(error, error_size, "open", code);
    paff_close(in);
    return NULL;
}

void paff_interrupt(PAFFInput *in) {
    if (in) atomic_store(&in->interrupted, true);
}

void paff_close(PAFFInput *in) {
    if (!in) return;
    avformat_close_input(&in->format);
    if (in->io) {
        av_freep(&in->io->buffer);
        avio_context_free(&in->io);
    }
    av_packet_free(&in->packet);
    free(in);
}

const char *paff_container(const PAFFInput *in) {
    return in->format->iformat ? in->format->iformat->name : "";
}

int64_t paff_duration_us(const PAFFInput *in) {
    return in->format->duration == AV_NOPTS_VALUE || in->format->duration < 0 ? 0 : in->format->duration;
}

int64_t paff_bit_rate(const PAFFInput *in) {
    return in->format->bit_rate;
}

int paff_stream_count(const PAFFInput *in) {
    return (int)in->format->nb_streams;
}

int paff_chapter_count(const PAFFInput *in) {
    return (int)in->format->nb_chapters;
}

bool paff_chapter(const PAFFInput *in, int index, int64_t *start_us, int64_t *end_us, const char **title) {
    if (index < 0 || index >= (int)in->format->nb_chapters) return false;
    const AVChapter *c = in->format->chapters[index];
    *start_us = FFMAX(0, av_rescale_q(c->start, c->time_base, AV_TIME_BASE_Q) - in->start_us);
    *end_us = c->end == AV_NOPTS_VALUE ? PAFF_NOPTS : av_rescale_q(c->end, c->time_base, AV_TIME_BASE_Q) - in->start_us;
    const AVDictionaryEntry *tag = av_dict_get(c->metadata, "title", NULL, 0);
    *title = tag ? tag->value : NULL;
    return true;
}

static void put16(uint8_t *p, unsigned v) {
    p[0] = (uint8_t)(v >> 8);
    p[1] = (uint8_t)v;
}

static void put32(uint8_t *p, unsigned v) {
    put16(p, v >> 16);
    put16(p + 2, v & 0xFFFF);
}

static unsigned scaled(AVRational v, int scale) {
    double x = av_q2d(v) * scale;
    return x > 0 ? (unsigned)lrint(x) : 0;
}

/// The body of an `mdcv` box: primaries in the order G, B, R.
static bool mastering_box(const AVMasteringDisplayMetadata *m, uint8_t out[24]) {
    if (!m->has_primaries || !m->has_luminance) return false;
    static const int order[3] = {1, 2, 0};
    for (int i = 0; i < 3; i++) {
        put16(out + i * 4, scaled(m->display_primaries[order[i]][0], 50000));
        put16(out + i * 4 + 2, scaled(m->display_primaries[order[i]][1], 50000));
    }
    put16(out + 12, scaled(m->white_point[0], 50000));
    put16(out + 14, scaled(m->white_point[1], 50000));
    put32(out + 16, scaled(m->max_luminance, 10000));
    put32(out + 20, scaled(m->min_luminance, 10000));
    return true;
}

/// The body of a `dvcC`/`dvvC` box.
static void dovi_box(const AVDOVIDecoderConfigurationRecord *d, uint8_t out[24]) {
    memset(out, 0, 24);
    out[0] = d->dv_version_major;
    out[1] = d->dv_version_minor;
    unsigned bits = (unsigned)(d->dv_profile & 0x7F) << 9 | (unsigned)(d->dv_level & 0x3F) << 3
        | (unsigned)(d->rpu_present_flag & 1) << 2 | (unsigned)(d->el_present_flag & 1) << 1
        | (unsigned)(d->bl_present_flag & 1);
    put16(out + 2, bits);
    out[4] = (uint8_t)((d->dv_bl_signal_compatibility_id & 0xF) << 4);
}

static const void *side_data(const AVCodecParameters *par, enum AVPacketSideDataType type) {
    const AVPacketSideData *sd = av_packet_side_data_get(par->coded_side_data, par->nb_coded_side_data, type);
    return sd ? sd->data : NULL;
}

/// Old files say application/x-truetype-font, and some say nothing at all.
static bool is_font(const AVCodecParameters *par, const AVDictionary *metadata, const char *name) {
    if (par->codec_id == AV_CODEC_ID_TTF || par->codec_id == AV_CODEC_ID_OTF) return true;
    const AVDictionaryEntry *type = av_dict_get(metadata, "mimetype", NULL, 0);
    if (type && (strstr(type->value, "font") || strstr(type->value, "opentype"))) return true;
    const char *dot = name ? strrchr(name, '.') : NULL;
    return dot && (!av_strcasecmp(dot, ".ttf") || !av_strcasecmp(dot, ".otf") || !av_strcasecmp(dot, ".ttc"));
}

static const AVDOVIDecoderConfigurationRecord *dovi_record(const AVStream *st) {
    return side_data(st->codecpar, AV_PKT_DATA_DOVI_CONF);
}

/// The enhancement layer of a profile 7 film in a track of its own, and its
/// base layer. The demuxer knows (stream groups), or the Dolby Vision record
/// says "no base layer in here", or these are the PIDs of a Blu-ray disc,
/// which has no record at all.
static bool dovi_layers(const PAFFInput *in, int *base, int *enhancement) {
    const AVFormatContext *f = in->format;
    for (unsigned i = 0; i < f->nb_stream_groups; i++) {
        const AVStreamGroup *group = f->stream_groups[i];
        if (group->type != AV_STREAM_GROUP_PARAMS_DOLBY_VISION || group->nb_streams != 2) continue;
        unsigned el = group->params.layered_video->el_index;
        if (el > 1) continue;
        *enhancement = group->streams[el]->index;
        *base = group->streams[1 - el]->index;
        return true;
    }
    bool ts = f->iformat && f->iformat->name && strstr(f->iformat->name, "mpegts");
    int picture = -1, layer = -1, disc_picture = -1, disc_layer = -1;
    for (unsigned i = 0; i < f->nb_streams; i++) {
        const AVStream *st = f->streams[i];
        if (st->codecpar->codec_id != AV_CODEC_ID_HEVC) continue;
        const AVDOVIDecoderConfigurationRecord *d = dovi_record(st);
        if (d && d->dv_profile == 7 && d->el_present_flag && !d->bl_present_flag) {
            if (layer < 0) layer = (int)i;
        } else if (picture < 0) {
            picture = (int)i;
        }
        if (ts && st->id == 0x1011) disc_picture = (int)i;
        if (ts && st->id == 0x1015) disc_layer = (int)i;
    }
    if (picture < 0 || layer < 0) {
        picture = disc_picture;
        layer = disc_layer;
    }
    *base = picture;
    *enhancement = layer;
    return picture >= 0 && layer >= 0;
}

bool paff_stream(const PAFFInput *in, int index, PAFFStream *out) {
    if (index < 0 || index >= (int)in->format->nb_streams) return false;
    AVStream *st = in->format->streams[index];
    const AVCodecParameters *par = st->codecpar;
    memset(out, 0, sizeof *out);
    out->index = index;
    out->codec = avcodec_get_name(par->codec_id);
    const AVDictionaryEntry *tag = av_dict_get(st->metadata, "title", NULL, 0);
    out->title = tag ? tag->value : NULL;
    tag = av_dict_get(st->metadata, "language", NULL, 0);
    out->language = tag ? tag->value : NULL;
    out->is_default = st->disposition & AV_DISPOSITION_DEFAULT;
    out->is_forced = st->disposition & AV_DISPOSITION_FORCED;
    out->attached_picture = st->disposition & (AV_DISPOSITION_ATTACHED_PIC | AV_DISPOSITION_TIMED_THUMBNAILS);
    out->extradata = par->extradata;
    out->extradata_size = par->extradata_size;
    out->bit_rate = par->bit_rate;
    out->profile = par->profile;
    switch (par->codec_type) {
    case AVMEDIA_TYPE_VIDEO: {
        out->kind = PAFF_VIDEO;
        out->width = par->width;
        out->height = par->height;
        AVRational sar = st->sample_aspect_ratio.num > 0 ? st->sample_aspect_ratio : par->sample_aspect_ratio;
        out->sar_num = sar.num > 0 && sar.den > 0 ? sar.num : 1;
        out->sar_den = sar.num > 0 && sar.den > 0 ? sar.den : 1;
        const int32_t *matrix = side_data(par, AV_PKT_DATA_DISPLAYMATRIX);
        double degrees = matrix ? av_display_rotation_get(matrix) : 0;
        out->rotation = isnan(degrees) ? 0 : (int)lrint(degrees);
        out->interlaced = par->field_order != AV_FIELD_UNKNOWN && par->field_order != AV_FIELD_PROGRESSIVE;
        AVRational rate = av_guess_frame_rate(in->format, st, NULL);
        out->fps = rate.num > 0 && rate.den > 0 ? av_q2d(rate) : 0;
        const AVPixFmtDescriptor *desc = av_pix_fmt_desc_get(par->format);
        if (desc) {
            out->bit_depth = desc->comp[0].depth;
            out->chroma = desc->nb_components < 3 ? 400
                : desc->log2_chroma_w == 0 ? 444 : desc->log2_chroma_h == 0 ? 422 : 420;
        }
        out->color_primaries = par->color_primaries;
        out->color_transfer = par->color_trc;
        out->color_matrix = par->color_space;
        out->full_range = par->color_range == AVCOL_RANGE_JPEG;
        const AVMasteringDisplayMetadata *m = side_data(par, AV_PKT_DATA_MASTERING_DISPLAY_METADATA);
        out->has_mastering = m && mastering_box(m, out->mastering);
        const AVContentLightMetadata *l = side_data(par, AV_PKT_DATA_CONTENT_LIGHT_LEVEL);
        if (l && l->MaxCLL) {
            out->has_light_level = true;
            put16(out->light_level, l->MaxCLL);
            put16(out->light_level + 2, l->MaxFALL);
        }
        const AVDOVIDecoderConfigurationRecord *d = side_data(par, AV_PKT_DATA_DOVI_CONF);
        if (d) {
            out->has_dovi = true;
            out->dovi_profile = d->dv_profile;
            dovi_box(d, out->dovi);
        }
        int base, layer;
        if (dovi_layers(in, &base, &layer)) {
            out->is_enhancement = index == layer;
            if (index == base) {
                out->has_enhancement_stream = true;
                out->enhancement_stream = layer;
                if (!d) d = dovi_record(in->format->streams[layer]);
                AVDOVIDecoderConfigurationRecord both = {.dv_version_major = 1};
                if (d) both = *d;
                both.dv_profile = 7;
                both.rpu_present_flag = both.el_present_flag = both.bl_present_flag = 1;
                out->has_dovi = true;
                out->dovi_profile = 7;
                dovi_box(&both, out->dovi);
            }
        }
        break;
    }
    case AVMEDIA_TYPE_AUDIO:
        out->kind = PAFF_AUDIO;
        out->sample_rate = par->sample_rate;
        out->channels = par->ch_layout.nb_channels;
        out->atmos = par->codec_id == AV_CODEC_ID_EAC3 && par->profile == AV_PROFILE_EAC3_DDP_ATMOS;
        out->lossless_objects = (par->codec_id == AV_CODEC_ID_TRUEHD && par->profile == AV_PROFILE_TRUEHD_ATMOS)
            || (par->codec_id == AV_CODEC_ID_DTS
                && (par->profile == AV_PROFILE_DTS_HD_MA_X || par->profile == AV_PROFILE_DTS_HD_MA_X_IMAX));
        break;
    case AVMEDIA_TYPE_SUBTITLE: {
        out->kind = PAFF_SUBTITLE;
        const AVCodecDescriptor *desc = avcodec_descriptor_get(par->codec_id);
        out->bitmap = desc && (desc->props & AV_CODEC_PROP_BITMAP_SUB);
        out->styled = par->codec_id == AV_CODEC_ID_ASS || par->codec_id == AV_CODEC_ID_SSA;
        break;
    }
    case AVMEDIA_TYPE_ATTACHMENT:
        tag = av_dict_get(st->metadata, "filename", NULL, 0);
        out->title = tag ? tag->value : NULL;
        out->kind = par->extradata_size > 0 && is_font(par, st->metadata, out->title) ? PAFF_FONT : PAFF_OTHER;
        break;
    default:
        out->kind = PAFF_OTHER;
    }
    return true;
}

void paff_enable(PAFFInput *in, int stream, bool enabled) {
    if (stream < 0 || stream >= (int)in->format->nb_streams) return;
    in->format->streams[stream]->discard = enabled ? AVDISCARD_DEFAULT : AVDISCARD_ALL;
}

static int64_t to_us(const PAFFInput *in, int64_t t, AVRational base) {
    return t == AV_NOPTS_VALUE ? PAFF_NOPTS : av_rescale_q(t, base, microseconds) - in->start_us;
}

int paff_read(PAFFInput *in, PAFFPacket *out) {
    for (;;) {
        av_packet_unref(in->packet);
        int code = av_read_frame(in->format, in->packet);
        if (code == AVERROR_EOF) return PAFF_EOF;
        if (code < 0) return code;
        AVStream *st = in->format->streams[in->packet->stream_index];
        // Some demuxers return discarded packets anyway.
        if (st->discard == AVDISCARD_ALL || !in->packet->size) continue;
        out->stream = in->packet->stream_index;
        out->pts_us = to_us(in, in->packet->pts, st->time_base);
        out->dts_us = to_us(in, in->packet->dts, st->time_base);
        out->duration_us = in->packet->duration > 0 ? av_rescale_q(in->packet->duration, st->time_base, microseconds) : 0;
        out->keyframe = in->packet->flags & AV_PKT_FLAG_KEY;
        out->data = in->packet->data;
        out->size = in->packet->size;
        return PAFF_OK;
    }
}

int paff_seek(PAFFInput *in, int64_t position_us) {
    int64_t target = position_us + in->start_us;
    int code = avformat_seek_file(in->format, -1, INT64_MIN, target, target, 0);
    // Files whose index starts after zero: the first key frame there is.
    if (code < 0) code = avformat_seek_file(in->format, -1, INT64_MIN, target, INT64_MAX, 0);
    return code < 0 ? code : 0;
}

int64_t paff_indexed_start(PAFFInput *in, int stream, int64_t position_us) {
    if (stream < 0 || stream >= (int)in->format->nb_streams) return PAFF_NOPTS;
    AVStream *st = in->format->streams[stream];
    int64_t target = av_rescale_q(position_us + in->start_us, microseconds, st->time_base);
    const AVIndexEntry *entry = avformat_index_get_entry_from_timestamp(st, target, AVSEEK_FLAG_BACKWARD | AVSEEK_FLAG_ANY);
    return entry && entry->timestamp <= target ? to_us(in, entry->timestamp, st->time_base) : PAFF_NOPTS;
}

// MARK: Decoder

PAFFDecoder *paff_decoder_open(PAFFInput *in, int stream, char *error, size_t error_size) {
    if (stream < 0 || stream >= (int)in->format->nb_streams) return NULL;
    const AVCodecParameters *par = in->format->streams[stream]->codecpar;
    const AVCodec *codec = avcodec_find_decoder(par->codec_id);
    if (!codec) {
        if (error && error_size) snprintf(error, error_size, "no decoder for %s", avcodec_get_name(par->codec_id));
        return NULL;
    }
    PAFFDecoder *dec = calloc(1, sizeof *dec);
    if (!dec) return NULL;
    dec->codec = avcodec_alloc_context3(codec);
    dec->frame = av_frame_alloc();
    dec->packet = av_packet_alloc();
    int code = AVERROR(ENOMEM);
    if (!dec->codec || !dec->frame || !dec->packet) goto failed;
    code = avcodec_parameters_to_context(dec->codec, par);
    if (code < 0) goto failed;
    // Timestamps pass through in microseconds.
    dec->codec->pkt_timebase = microseconds;
    dec->codec->thread_count = 0;
    code = avcodec_open2(dec->codec, codec, NULL);
    if (code < 0) goto failed;
    return dec;
failed:
    fail(error, error_size, codec->name, code);
    paff_decoder_close(dec);
    return NULL;
}

void paff_decoder_close(PAFFDecoder *dec) {
    if (!dec) return;
    avcodec_free_context(&dec->codec);
    av_frame_free(&dec->frame);
    av_packet_free(&dec->packet);
    sws_freeContext(dec->scale);
    swr_free(&dec->resample);
    av_channel_layout_uninit(&dec->in_layout);
    av_free(dec->samples);
    free(dec);
}

void paff_decoder_flush(PAFFDecoder *dec) {
    avcodec_flush_buffers(dec->codec);
    // Drops what the resampler still holds.
    swr_free(&dec->resample);
}

static int fill(PAFFDecoder *dec, const PAFFPacket *packet) {
    av_packet_unref(dec->packet);
    int code = av_new_packet(dec->packet, packet->size);
    if (code < 0) return code;
    memcpy(dec->packet->data, packet->data, (size_t)packet->size);
    dec->packet->pts = packet->pts_us == PAFF_NOPTS ? AV_NOPTS_VALUE : packet->pts_us;
    dec->packet->dts = packet->dts_us == PAFF_NOPTS ? AV_NOPTS_VALUE : packet->dts_us;
    dec->packet->duration = packet->duration_us;
    if (packet->keyframe) dec->packet->flags |= AV_PKT_FLAG_KEY;
    return 0;
}

static int result(int code) {
    if (code == AVERROR(EAGAIN)) return PAFF_AGAIN;
    if (code == AVERROR_EOF) return PAFF_EOF;
    return code < 0 ? code : PAFF_OK;
}

int paff_decoder_send(PAFFDecoder *dec, const PAFFPacket *packet) {
    if (!packet) return result(avcodec_send_packet(dec->codec, NULL));
    int code = fill(dec, packet);
    if (code < 0) return code;
    code = avcodec_send_packet(dec->codec, dec->packet);
    av_packet_unref(dec->packet);
    return result(code);
}

static int64_t frame_pts(const AVFrame *frame) {
    return frame->best_effort_timestamp == AV_NOPTS_VALUE ? PAFF_NOPTS : frame->best_effort_timestamp;
}

int paff_decoder_picture(PAFFDecoder *dec, PAFFPicture *out) {
    int code = avcodec_receive_frame(dec->codec, dec->frame);
    if (code < 0) return result(code);
    const AVPixFmtDescriptor *desc = av_pix_fmt_desc_get(dec->frame->format);
    out->pts_us = frame_pts(dec->frame);
    out->width = dec->frame->width;
    out->height = dec->frame->height;
    out->deep = desc && desc->comp[0].depth > 8;
    out->color_primaries = dec->frame->color_primaries;
    out->color_transfer = dec->frame->color_trc;
    out->color_matrix = dec->frame->colorspace;
    out->full_range = dec->frame->color_range == AVCOL_RANGE_JPEG;
    return PAFF_OK;
}

int paff_decoder_copy_picture(PAFFDecoder *dec, uint8_t *luma, int luma_stride, uint8_t *chroma, int chroma_stride) {
    const AVFrame *f = dec->frame;
    const AVPixFmtDescriptor *desc = av_pix_fmt_desc_get(f->format);
    enum AVPixelFormat to = desc && desc->comp[0].depth > 8 ? AV_PIX_FMT_P010 : AV_PIX_FMT_NV12;
    // The same size and, below, the same range: only the layout changes.
    dec->scale = sws_getCachedContext(dec->scale, f->width, f->height, f->format, f->width, f->height, to,
                                      SWS_BILINEAR, NULL, NULL, NULL);
    if (!dec->scale) return AVERROR(ENOMEM);
    int full = f->color_range == AVCOL_RANGE_JPEG;
    const int *coefficients = sws_getCoefficients(f->colorspace == AVCOL_SPC_UNSPECIFIED ? SWS_CS_DEFAULT : f->colorspace);
    sws_setColorspaceDetails(dec->scale, coefficients, full, coefficients, full, 0, 1 << 16, 1 << 16);
    uint8_t *planes[4] = {luma, chroma, NULL, NULL};
    int strides[4] = {luma_stride, chroma_stride, 0, 0};
    int code = sws_scale(dec->scale, (const uint8_t *const *)f->data, f->linesize, 0, f->height, planes, strides);
    return code < 0 ? code : 0;
}

/// A resampler from the layout of the frame to interleaved float with the
/// speakers Core Audio can name; at most 8 channels.
static int prepare_resampler(PAFFDecoder *dec) {
    const AVFrame *f = dec->frame;
    if (dec->resample && dec->in_rate == f->sample_rate && dec->in_format == f->format
        && !av_channel_layout_compare(&dec->in_layout, &f->ch_layout)) {
        return 0;
    }
    swr_free(&dec->resample);
    av_channel_layout_uninit(&dec->in_layout);
    int code = av_channel_layout_copy(&dec->in_layout, &f->ch_layout);
    if (code < 0) return code;
    dec->in_rate = f->sample_rate;
    dec->in_format = f->format;
    AVChannelLayout from = {0}, to = {0};
    int channels = f->ch_layout.nb_channels;
    if (f->ch_layout.order == AV_CHANNEL_ORDER_NATIVE) {
        av_channel_layout_copy(&from, &f->ch_layout);
    } else {
        av_channel_layout_default(&from, channels);
    }
    uint64_t mask = from.order == AV_CHANNEL_ORDER_NATIVE ? from.u.mask : 0;
    // Bits up to side right are the same in Core Audio's channel bitmap.
    if (!mask || channels > 8 || mask >> 11) {
        av_channel_layout_default(&to, channels > 8 ? 8 : channels);
        mask = to.order == AV_CHANNEL_ORDER_NATIVE ? to.u.mask : 0;
    } else {
        av_channel_layout_copy(&to, &from);
    }
    dec->out_mask = (uint32_t)mask;
    code = swr_alloc_set_opts2(&dec->resample, &to, AV_SAMPLE_FMT_FLT, f->sample_rate, &from, f->format, f->sample_rate,
                               0, NULL);
    if (code >= 0) code = swr_init(dec->resample);
    dec->samples_capacity = 0;
    av_freep(&dec->samples);
    av_channel_layout_uninit(&from);
    av_channel_layout_uninit(&to);
    if (code < 0) swr_free(&dec->resample);
    return code;
}

int paff_decoder_sound(PAFFDecoder *dec, PAFFSound *out) {
    int code = avcodec_receive_frame(dec->codec, dec->frame);
    if (code < 0) return result(code);
    code = prepare_resampler(dec);
    if (code < 0) return code;
    const AVFrame *f = dec->frame;
    int channels = f->ch_layout.nb_channels > 8 ? 8 : f->ch_layout.nb_channels;
    int need = f->nb_samples * channels;
    if (need > dec->samples_capacity) {
        av_freep(&dec->samples);
        dec->samples = av_malloc_array((size_t)need, sizeof(float));
        if (!dec->samples) return AVERROR(ENOMEM);
        dec->samples_capacity = need;
    }
    uint8_t *planes[1] = {(uint8_t *)dec->samples};
    int frames = swr_convert(dec->resample, planes, f->nb_samples, (const uint8_t **)f->extended_data, f->nb_samples);
    if (frames < 0) return frames;
    out->pts_us = frame_pts(f);
    out->sample_rate = f->sample_rate;
    out->channels = channels;
    out->channel_mask = dec->out_mask;
    out->frames = frames;
    out->samples = dec->samples;
    return PAFF_OK;
}

// MARK: Text subtitles

/// The text of an ASS event line ("order,layer,style,name,l,r,v,effect,text"):
/// without override blocks; \N and \n are line breaks, \h a space. Drawings
/// (\p1 … \p0) are not text.
static char *plain_text(const char *ass) {
    const char *p = ass;
    for (int commas = 0; commas < 8; commas++) {
        const char *next = strchr(p, ',');
        if (!next) break;
        p = next + 1;
    }
    char *out = av_malloc(strlen(p) + 1), *w = out;
    if (!out) return NULL;
    bool drawing = false;
    while (*p) {
        const char *end;
        if (*p == '{' && (end = strchr(p, '}'))) {
            for (const char *q = p; q < end; q++) {
                if (q[0] == '\\' && q[1] == 'p' && q[2] >= '0' && q[2] <= '9') drawing = q[2] != '0';
            }
            p = end + 1;
        } else if (p[0] == '\\' && (p[1] == 'N' || p[1] == 'n')) {
            if (!drawing) *w++ = '\n';
            p += 2;
        } else if (p[0] == '\\' && p[1] == 'h') {
            if (!drawing) *w++ = ' ';
            p += 2;
        } else {
            if (!drawing && *p != '\r') *w++ = *p;
            p++;
        }
    }
    while (w > out && (w[-1] == '\n' || w[-1] == ' ')) w--;
    *w = 0;
    return out;
}

static char *joined_lines(const char *a, const char *b) {
    size_t size = strlen(a) + strlen(b) + 2;
    char *out = av_malloc(size);
    if (out) snprintf(out, size, "%s\n%s", a, b);
    return out;
}

char *paff_decoder_text(PAFFDecoder *dec, const PAFFPacket *packet, int64_t *duration_us) {
    if (fill(dec, packet) < 0) return NULL;
    AVSubtitle sub = {0};
    int got = 0;
    int code = avcodec_decode_subtitle2(dec->codec, &sub, &got, dec->packet);
    av_packet_unref(dec->packet);
    if (code < 0 || !got) return NULL;
    char *all = NULL;
    for (unsigned i = 0; i < sub.num_rects; i++) {
        const AVSubtitleRect *r = sub.rects[i];
        char *text = r->ass ? plain_text(r->ass) : r->text ? av_strdup(r->text) : NULL;
        if (text && *text) {
            char *joined = all ? joined_lines(all, text) : av_strdup(text);
            av_free(all);
            all = joined;
        }
        av_free(text);
    }
    if (duration_us) {
        *duration_us = packet->duration_us > 0 ? packet->duration_us
            : sub.end_display_time && sub.end_display_time != UINT32_MAX ? (int64_t)sub.end_display_time * 1000 : 0;
    }
    avsubtitle_free(&sub);
    return all;
}

// MARK: Picture subtitles

/// Draws the palette pictures of `sub` into one premultiplied BGRA picture.
static int join_rects(const AVSubtitle *sub, PAFFSubtitlePicture *out) {
    int left = INT32_MAX, top = INT32_MAX, right = 0, bottom = 0;
    for (unsigned i = 0; i < sub->num_rects; i++) {
        const AVSubtitleRect *r = sub->rects[i];
        if (r->type != SUBTITLE_BITMAP || r->w <= 0 || r->h <= 0 || !r->data[0] || !r->data[1]) continue;
        left = FFMIN(left, r->x);
        top = FFMIN(top, r->y);
        right = FFMAX(right, r->x + r->w);
        bottom = FFMAX(bottom, r->y + r->h);
    }
    if (right <= left || bottom <= top) return PAFF_OK;
    // The sizes come from the file.
    if ((int64_t)(right - left) * (bottom - top) > 8192 * 8192) return AVERROR_INVALIDDATA;
    out->x = left;
    out->y = top;
    out->width = right - left;
    out->height = bottom - top;
    out->bgra = av_calloc((size_t)out->width * (size_t)out->height, 4);
    if (!out->bgra) return AVERROR(ENOMEM);
    for (unsigned i = 0; i < sub->num_rects; i++) {
        const AVSubtitleRect *r = sub->rects[i];
        if (r->type != SUBTITLE_BITMAP || r->w <= 0 || r->h <= 0 || !r->data[0] || !r->data[1]) continue;
        uint32_t colors[256] = {0};
        const uint32_t *palette = (const uint32_t *)r->data[1];
        for (int n = 0; n < FFMIN(r->nb_colors, 256); n++) {
            uint32_t v = palette[n], a = v >> 24;
            uint32_t red = ((v >> 16 & 0xFF) * a + 127) / 255, green = ((v >> 8 & 0xFF) * a + 127) / 255;
            uint32_t blue = ((v & 0xFF) * a + 127) / 255;
            colors[n] = a << 24 | red << 16 | green << 8 | blue;
        }
        for (int y = 0; y < r->h; y++) {
            const uint8_t *from = r->data[0] + (ptrdiff_t)y * r->linesize[0];
            uint32_t *to = (uint32_t *)out->bgra + (ptrdiff_t)(r->y - top + y) * out->width + (r->x - left);
            for (int x = 0; x < r->w; x++) to[x] = colors[from[x]];
        }
    }
    return PAFF_OK;
}

int paff_decoder_subtitle_picture(PAFFDecoder *dec, const PAFFPacket *packet, PAFFSubtitlePicture *out) {
    memset(out, 0, sizeof *out);
    int code = fill(dec, packet);
    if (code < 0) return code;
    AVSubtitle sub = {0};
    int got = 0;
    code = avcodec_decode_subtitle2(dec->codec, &sub, &got, dec->packet);
    av_packet_unref(dec->packet);
    if (code < 0) return code;
    if (!got) return PAFF_AGAIN;
    out->canvas_width = dec->codec->width;
    out->canvas_height = dec->codec->height;
    int64_t base = packet->pts_us != PAFF_NOPTS ? packet->pts_us : packet->dts_us;
    out->start_us = base + (int64_t)sub.start_display_time * 1000;
    out->end_us = PAFF_NOPTS;
    if (sub.end_display_time && sub.end_display_time != UINT32_MAX && sub.end_display_time > sub.start_display_time) {
        out->end_us = base + (int64_t)sub.end_display_time * 1000;
    } else if (packet->duration_us > 0 && sub.num_rects) {
        out->end_us = base + packet->duration_us;
    }
    code = join_rects(&sub, out);
    avsubtitle_free(&sub);
    return code;
}

void paff_free(void *pointer) {
    av_free(pointer);
}

const char *paff_version(void) {
    static char text[32];
    if (!text[0]) {
        unsigned v = avcodec_version();
        snprintf(text, sizeof text, "avcodec %u.%u.%u", AV_VERSION_MAJOR(v), AV_VERSION_MINOR(v), AV_VERSION_MICRO(v));
    }
    return text;
}

// MARK: Annex B

/// Offset of the next 00 00 01 at or after `i`, or `size`.
static int start_code(const uint8_t *d, int i, int size) {
    for (; i + 3 <= size; i++) {
        if (d[i] == 0 && d[i + 1] == 0 && d[i + 2] == 1) return i;
    }
    return size;
}

bool paff_is_annexb(const uint8_t *d, int size) {
    return size >= 4 && d[0] == 0 && d[1] == 0 && (d[2] == 1 || (d[2] == 0 && d[3] == 1));
}

int paff_annexb_to_lengths(const uint8_t *d, int size, uint8_t *out, int capacity) {
    int at = start_code(d, 0, size), written = 0;
    while (at < size) {
        int from = at + 3;
        int next = start_code(d, from, size);
        int to = next;
        // The zero byte of a 4-byte start code, and trailing zeros.
        while (to > from && d[to - 1] == 0) to--;
        int length = to - from;
        if (length > 0) {
            if (written + 4 + length > capacity) return -1;
            put32(out + written, (unsigned)length);
            memcpy(out + written + 4, d + from, (size_t)length);
            written += 4 + length;
        }
        at = next;
    }
    return written;
}
