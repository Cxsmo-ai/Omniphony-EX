/*
 * Native AVS3-P3 / Audio Vivid (AV3A) elementary stream demuxer for mpv.
 *
 * Probes for the 12-bit 0x0FFF sync word + valid AVS3-P3 frame header,
 * computes exact frame length from the bitrate/sample-rate tables, and
 * emits frame-aligned packets for ad_orender (orender.dll + av3a_bridge).
 */

#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#include "common/common.h"
#include "common/msg.h"
#include "demux.h"
#include "packet.h"
#include "stheader.h"
#include "stream/stream.h"

#define AV3A_FRAME_SAMPLES 1024
#define AV3A_MAX_HEADER_BYTES 9
#define AV3A_MAX_PAYLOAD_BYTES 12300

static const uint32_t av3a_sample_rates[9] = {
    192000, 96000, 48000, 44100, 32000, 24000, 22050, 16000, 8000,
};

static const uint32_t br_mono[12] = {
    16000, 32000, 44000, 56000, 64000, 72000, 80000, 96000, 128000, 144000, 164000, 192000,
};
static const uint32_t br_stereo[11] = {
    24000, 32000, 48000, 64000, 80000, 96000, 128000, 144000, 192000, 256000, 320000,
};
static const uint32_t br_mc_5_1[12] = {
    192000, 256000, 320000, 384000, 448000, 512000, 640000, 720000, 144000, 96000, 128000, 160000,
};
static const uint32_t br_mc_7_1[8] = {
    192000, 480000, 256000, 384000, 576000, 640000, 128000, 160000,
};
static const uint32_t br_mc_4_0[5] = {48000, 96000, 128000, 192000, 256000};
static const uint32_t br_mc_5_1_2[4] = {152000, 320000, 480000, 576000};
static const uint32_t br_mc_5_1_4[6] = {176000, 384000, 576000, 704000, 256000, 448000};
static const uint32_t br_mc_7_1_2[5] = {216000, 480000, 576000, 384000, 768000};
static const uint32_t br_mc_7_1_4[5] = {240000, 608000, 384000, 512000, 832000};
static const uint32_t br_hoa1[5] = {48000, 96000, 128000, 192000, 256000};
static const uint32_t br_hoa2[7] = {192000, 256000, 320000, 384000, 480000, 512000, 640000};
static const uint32_t br_hoa3[6] = {256000, 320000, 384000, 512000, 640000, 896000};

static uint32_t read_bits(const uint8_t *buf, size_t *bit_pos, int n)
{
    uint32_t val = 0;
    for (int i = 0; i < n; i++) {
        size_t pos = (*bit_pos)++;
        val = (val << 1) | ((buf[pos >> 3] >> (7 - (pos & 7))) & 1U);
    }
    return val;
}

static bool lookup_bitrate(uint8_t cfg, uint8_t idx, uint32_t *out_br)
{
    const uint32_t *tbl = NULL;
    size_t len = 0;
    switch (cfg) {
    case 0:  tbl = br_mono;     len = MP_ARRAY_SIZE(br_mono);     break;
    case 1:  tbl = br_stereo;   len = MP_ARRAY_SIZE(br_stereo);   break;
    case 2:  tbl = br_mc_5_1;   len = MP_ARRAY_SIZE(br_mc_5_1);   break;
    case 3:  tbl = br_mc_7_1;   len = MP_ARRAY_SIZE(br_mc_7_1);   break;
    case 6:  tbl = br_mc_4_0;   len = MP_ARRAY_SIZE(br_mc_4_0);   break;
    case 7:  tbl = br_mc_5_1_2; len = MP_ARRAY_SIZE(br_mc_5_1_2); break;
    case 8:  tbl = br_mc_5_1_4; len = MP_ARRAY_SIZE(br_mc_5_1_4); break;
    case 9:  tbl = br_mc_7_1_2; len = MP_ARRAY_SIZE(br_mc_7_1_2); break;
    case 10: tbl = br_mc_7_1_4; len = MP_ARRAY_SIZE(br_mc_7_1_4); break;
    case 11: tbl = br_hoa1;     len = MP_ARRAY_SIZE(br_hoa1);     break;
    case 12: tbl = br_hoa2;     len = MP_ARRAY_SIZE(br_hoa2);     break;
    case 13: tbl = br_hoa3;     len = MP_ARRAY_SIZE(br_hoa3);     break;
    default: return false;
    }
    if (idx >= len)
        return false;
    *out_br = tbl[idx];
    return true;
}

static uint8_t cfg_channels(uint8_t cfg)
{
    switch (cfg) {
    case 0: return 1;
    case 1: return 2;
    case 2: return 6;
    case 3: case 7: return 8;
    case 6: case 11: return 4;
    case 8: case 9: return 10;
    case 10: return 12;
    case 12: return 9;
    case 13: return 16;
    default: return 0;
    }
}

static bool parse_av3a_header(const uint8_t *buf, size_t len,
                              uint32_t *out_sr, uint32_t *out_br,
                              size_t *out_frame_len)
{
    if (len < AV3A_MAX_HEADER_BYTES)
        return false;

    size_t bit_pos = 0;
    if (read_bits(buf, &bit_pos, 12) != 0x0FFF)
        return false;
    if (read_bits(buf, &bit_pos, 4) != 2) // AVS3-P3
        return false;
    if (read_bits(buf, &bit_pos, 1) != 0) // ancillary_data
        return false;

    uint32_t nn_type = read_bits(buf, &bit_pos, 3);
    if (nn_type > 1)
        return false;
    uint32_t profile = read_bits(buf, &bit_pos, 3);
    if (profile > 2)
        return false;
    uint32_t sr_idx = read_bits(buf, &bit_pos, 4);
    if (sr_idx >= MP_ARRAY_SIZE(av3a_sample_rates))
        return false;
    uint32_t sample_rate = av3a_sample_rates[sr_idx];
    read_bits(buf, &bit_pos, 8); // crc_high

    uint32_t bitrate = 0;
    uint32_t header_budget = 56;
    uint8_t channels = 0;

    if (profile == 0) {
        uint8_t cfg = (uint8_t)read_bits(buf, &bit_pos, 7);
        if (cfg >= 11)
            return false;
        channels = cfg_channels(cfg);
        if (read_bits(buf, &bit_pos, 2) > 2)
            return false;
        uint8_t br_idx = (uint8_t)read_bits(buf, &bit_pos, 4);
        if (!lookup_bitrate(cfg, br_idx, &bitrate))
            return false;
        read_bits(buf, &bit_pos, 8); // crc_low
    } else if (profile == 1) {
        uint32_t bed_type = read_bits(buf, &bit_pos, 2);
        if (bed_type == 0) {
            uint8_t objs = (uint8_t)read_bits(buf, &bit_pos, 7) + 1;
            uint8_t obj_br_idx = (uint8_t)read_bits(buf, &bit_pos, 4);
            uint32_t obj_br = 0;
            if (!lookup_bitrate(0, obj_br_idx, &obj_br))
                return false;
            channels = objs;
            bitrate = obj_br * objs;
            header_budget = 64;
        } else if (bed_type == 1) {
            uint8_t cfg = (uint8_t)read_bits(buf, &bit_pos, 7);
            if (cfg == 0 || cfg >= 11)
                return false;
            uint8_t bed_ch = cfg_channels(cfg);
            uint8_t bed_br_idx = (uint8_t)read_bits(buf, &bit_pos, 4);
            uint32_t bed_br = 0;
            if (!lookup_bitrate(cfg, bed_br_idx, &bed_br))
                return false;
            uint8_t objs = (uint8_t)read_bits(buf, &bit_pos, 7) + 1;
            uint8_t obj_br_idx = (uint8_t)read_bits(buf, &bit_pos, 4);
            uint32_t obj_br = 0;
            if (!lookup_bitrate(0, obj_br_idx, &obj_br))
                return false;
            channels = bed_ch + objs;
            bitrate = bed_br + obj_br * objs;
            header_budget = 72;
        } else {
            return false;
        }
        if (read_bits(buf, &bit_pos, 2) > 2)
            return false;
        read_bits(buf, &bit_pos, 8); // crc_low
    } else {
        uint8_t order = (uint8_t)read_bits(buf, &bit_pos, 4) + 1;
        if (order < 1 || order > 3)
            return false;
        uint8_t cfg = 10 + order;
        channels = cfg_channels(cfg);
        if (read_bits(buf, &bit_pos, 2) > 2)
            return false;
        uint8_t br_idx = (uint8_t)read_bits(buf, &bit_pos, 4);
        if (!lookup_bitrate(cfg, br_idx, &bitrate))
            return false;
        read_bits(buf, &bit_pos, 8); // crc_low
    }

    if (channels == 0 || channels > 16)
        return false;

    uint64_t total_bits = ((uint64_t)bitrate * AV3A_FRAME_SAMPLES) / sample_rate;
    if (total_bits <= header_budget)
        return false;
    size_t payload_len = (size_t)((total_bits - header_budget + 7) / 8);
    if (payload_len == 0 || payload_len > AV3A_MAX_PAYLOAD_BYTES)
        return false;
    size_t header_len = (bit_pos + 7) / 8;

    *out_sr = sample_rate;
    *out_br = bitrate;
    *out_frame_len = header_len + payload_len;
    return true;
}

struct priv {
    struct sh_stream *sh;
    uint32_t sample_rate;
    uint64_t frame_index;
};

static int demux_av3a_open(struct demuxer *demuxer, enum demux_check check)
{
    uint8_t probe[AV3A_MAX_HEADER_BYTES + AV3A_MAX_PAYLOAD_BYTES + AV3A_MAX_HEADER_BYTES];
    int n = stream_read_peek(demuxer->stream, probe, sizeof(probe));
    if (n < AV3A_MAX_HEADER_BYTES)
        return -1;

    uint32_t sr = 0, br = 0;
    size_t frame_len = 0;
    if (!parse_av3a_header(probe, (size_t)n, &sr, &br, &frame_len))
        return -1;

    // Require a second consecutive valid frame when enough bytes exist.
    if ((size_t)n >= frame_len + AV3A_MAX_HEADER_BYTES) {
        uint32_t sr2 = 0, br2 = 0;
        size_t frame_len2 = 0;
        if (!parse_av3a_header(probe + frame_len, (size_t)n - frame_len, &sr2, &br2, &frame_len2))
            return -1;
    }

    struct sh_stream *sh = demux_alloc_sh_stream(STREAM_AUDIO);
    sh->codec->codec = "av3a";
    sh->codec->samplerate = (int)sr;
    sh->codec->bitrate = (int)br;
    mp_chmap_from_channels(&sh->codec->channels, 2);
    demux_add_sh_stream(demuxer, sh);

    struct priv *p = talloc_zero(demuxer, struct priv);
    p->sh = sh;
    p->sample_rate = sr;
    demuxer->priv = p;

    int64_t total_size = stream_get_size(demuxer->stream);
    if (total_size > 0 && br > 0)
        demuxer->duration = (double)total_size * 8.0 / (double)br;
    demuxer->seekable = demuxer->stream->seekable;
    demuxer->filetype = "av3a";

    return 0;
}

static bool demux_av3a_read_packet(struct demuxer *demuxer, struct demux_packet **pkt)
{
    struct priv *p = demuxer->priv;
    uint8_t hdr[AV3A_MAX_HEADER_BYTES];
    int n = stream_read_peek(demuxer->stream, hdr, sizeof(hdr));
    if (n < AV3A_MAX_HEADER_BYTES)
        return false;

    uint32_t sr = 0, br = 0;
    size_t frame_len = 0;
    if (!parse_av3a_header(hdr, (size_t)n, &sr, &br, &frame_len))
        return false;

    struct demux_packet *dp = new_demux_packet(demuxer->packet_pool, frame_len);
    if (!dp)
        return false;

    int got = stream_read(demuxer->stream, dp->buffer, (int)frame_len);
    if (got < (int)frame_len) {
        talloc_free(dp);
        return false;
    }

    dp->stream = p->sh->index;
    dp->keyframe = true;
    dp->pts = (double)(p->frame_index * AV3A_FRAME_SAMPLES) / (double)p->sample_rate;
    dp->duration = (double)AV3A_FRAME_SAMPLES / (double)p->sample_rate;
    p->frame_index++;
    *pkt = dp;
    return true;
}

static void demux_av3a_seek(struct demuxer *demuxer, double seek_pts, int flags)
{
    struct priv *p = demuxer->priv;
    int64_t total_size = stream_get_size(demuxer->stream);
    double target_pts = seek_pts;
    if ((flags & SEEK_FACTOR) && demuxer->duration > 0)
        target_pts = seek_pts * demuxer->duration;
    if (target_pts < 0)
        target_pts = 0;

    if (total_size > 0 && demuxer->duration > 0) {
        int64_t pos = (int64_t)((target_pts / demuxer->duration) * (double)total_size);
        pos = MPCLAMP(pos, 0, total_size);
        stream_seek(demuxer->stream, pos);
        // Resync to next valid AV3A frame header
        uint8_t scan[AV3A_MAX_HEADER_BYTES + AV3A_MAX_PAYLOAD_BYTES];
        int n = stream_read_peek(demuxer->stream, scan, sizeof(scan));
        for (int i = 0; i + AV3A_MAX_HEADER_BYTES <= n; i++) {
            uint32_t sr = 0, br = 0;
            size_t fl = 0;
            if (parse_av3a_header(scan + i, (size_t)(n - i), &sr, &br, &fl)) {
                stream_seek(demuxer->stream, pos + i);
                p->frame_index = (uint64_t)((target_pts * p->sample_rate) / AV3A_FRAME_SAMPLES);
                return;
            }
        }
    }
    stream_seek(demuxer->stream, 0);
    p->frame_index = 0;
}

const demuxer_desc_t demuxer_desc_av3a = {
    .name = "av3a",
    .desc = "Audio Vivid (AVS3-P3)",
    .open = demux_av3a_open,
    .read_packet = demux_av3a_read_packet,
    .seek = demux_av3a_seek,
};
