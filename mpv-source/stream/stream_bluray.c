/*
 * Copyright (C) 2010 Benjamin Zores <ben@geexbox.org>
 *
 * This file is part of mpv.
 *
 * mpv is free software; you can redistribute it and/or
 * modify it under the terms of the GNU Lesser General Public
 * License as published by the Free Software Foundation; either
 * version 2.1 of the License, or (at your option) any later version.
 *
 * mpv is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU Lesser General Public License for more details.
 *
 * You should have received a copy of the GNU Lesser General Public
 * License along with mpv.  If not, see <http://www.gnu.org/licenses/>.
 */

/*
 * Blu-ray parser/reader using libbluray
 *  Use 'git clone git://git.videolan.org/libbluray' to get it.
 *
 * TODO:
 *  - Add descrambled keys database support (KEYDB.cfg)
 *
 */

#include <string.h>
#include <assert.h>
#include <stdatomic.h>
#ifdef _WIN32
#include <windows.h>
#endif

#include <libbluray/bluray.h>
#include <libbluray/meta_data.h>
#include <libbluray/overlay.h>
#include <libbluray/keys.h>
#include <libbluray/bluray-version.h>
#include <libbluray/log_control.h>
#include <libavutil/common.h>

#include "config.h"
#include "mpv_talloc.h"
#include "common/common.h"
#include "common/msg.h"
#include "options/m_config.h"
#include "options/options.h"
#include "options/path.h"
#include "stream.h"
#include "misc/thread_tools.h"
#include "osdep/timer.h"
#include "osdep/threads.h"
#include "sub/osd.h"
#include "sub/img_convert.h"
#include "video/mp_image.h"

#define BLURAY_SECTOR_SIZE     6144

#define BLURAY_DEFAULT_ANGLE      0
#define BLURAY_DEFAULT_CHAPTER    0
#define BLURAY_PLAYLIST_TITLE    -3
#define BLURAY_DEFAULT_TITLE     -2
#define BLURAY_MENU_TITLE        -1

// 90khz ticks
#define BD_TIMEBASE (90000)
#define BD_TIME_TO_MP(x) ((x) / (double)(BD_TIMEBASE))
#define BD_TIME_FROM_MP(x) ((uint64_t)(x * BD_TIMEBASE))

// copied from aacs.h in libaacs
#define AACS_ERROR_CORRUPTED_DISC -1 /* opening or reading of AACS files failed */
#define AACS_ERROR_NO_CONFIG      -2 /* missing config file */
#define AACS_ERROR_NO_PK          -3 /* no matching processing key */
#define AACS_ERROR_NO_CERT        -4 /* no valid certificate */
#define AACS_ERROR_CERT_REVOKED   -5 /* certificate has been revoked */
#define AACS_ERROR_MMC_OPEN       -6 /* MMC open failed (no MMC drive ?) */
#define AACS_ERROR_MMC_FAILURE    -7 /* MMC failed */
#define AACS_ERROR_NO_DK          -8 /* no matching device key */


#define OPT_BASE_STRUCT struct mp_bluray_opts
const struct m_sub_options stream_bluray_conf = {
    .opts = (const struct m_option[]) {
        {"device", OPT_STRING(bluray_device), .flags = M_OPT_FILE},
        {"angle", OPT_INT(angle), M_RANGE(1, 999)},
        {0},
    },
    .size = sizeof(struct mp_bluray_opts),
    .defaults = &(const struct mp_bluray_opts){
        .angle = 1,
    },
};

#define BD_CACHE_SLOTS 128
#define BD_CACHE_BLOCK_LBAS 32 // 64 KB per slot (8 MB total)

struct bd_cache_slot {
    int64_t base_lba;
    uint64_t stamp;
    int valid_lbas;
    uint8_t data[BD_CACHE_BLOCK_LBAS * 2048];
};

struct bluray_priv_s {
    struct mp_log *log;
    BLURAY *bd;
    BLURAY_TITLE_INFO *title_info;
    stream_t *iso_stream;
    struct bd_cache_slot *cache;
    uint64_t cache_clock;
    int num_titles;
    int current_angle;
    int current_title;
    int current_playlist;

    int cfg_title;
    int cfg_playlist;
    char *cfg_device;

    mp_mutex io_lock;
    mp_mutex ov_lock;
    BD_ARGB_BUFFER argb_buf;
    bool overlay_dirty;
    bool overlay_visible;
    bool menu_active;
    atomic_bool flush_pending;
    atomic_uint_fast64_t playlist_gen;
    uint8_t *pending_buf;
    int pending_cap;
    int pending_len;
    int pending_off;
    int ov_change_id;

    struct mp_bluray_opts *opts;
    struct m_config_cache *opts_cache;
};

static int bluray_read_blocks(void *handle, void *buf, int lba, int num_blocks)
{
    struct bluray_priv_s *b = handle;
    if (!b || !b->iso_stream || num_blocks <= 0)
        return 0;

    mp_mutex_lock(&b->io_lock);
    if (!b->cache) {
        b->cache = calloc(BD_CACHE_SLOTS, sizeof(struct bd_cache_slot));
        for (int i = 0; i < BD_CACHE_SLOTS; i++)
            b->cache[i].base_lba = -1;
    }

    // Serve small metadata/playlist reads from 64 KB LRU cache
    if (b->cache && num_blocks <= BD_CACHE_BLOCK_LBAS) {
        int64_t aligned = ((int64_t)lba / BD_CACHE_BLOCK_LBAS) * BD_CACHE_BLOCK_LBAS;
        if (lba + num_blocks <= aligned + BD_CACHE_BLOCK_LBAS) {
            struct bd_cache_slot *hit = NULL;
            struct bd_cache_slot *lru = &b->cache[0];
            for (int i = 0; i < BD_CACHE_SLOTS; i++) {
                if (b->cache[i].base_lba == aligned) {
                    hit = &b->cache[i];
                    break;
                }
                if (b->cache[i].stamp < lru->stamp)
                    lru = &b->cache[i];
            }
            if (!hit) {
                if (stream_seek(b->iso_stream, aligned * 2048)) {
                    int got = stream_read(b->iso_stream, lru->data, BD_CACHE_BLOCK_LBAS * 2048);
                    if (got > 0) {
                        lru->base_lba = aligned;
                        lru->valid_lbas = got / 2048;
                        hit = lru;
                    }
                }
            }
            if (hit) {
                hit->stamp = ++b->cache_clock;
                int offset_lba = (int)(lba - aligned);
                int avail = hit->valid_lbas - offset_lba;
                int take = num_blocks < avail ? num_blocks : avail;
                if (take > 0) {
                    memcpy(buf, hit->data + (size_t)offset_lba * 2048, (size_t)take * 2048);
                    mp_mutex_unlock(&b->io_lock);
                    return take;
                }
            }
        }
    }

    int64_t off = (int64_t)lba * 2048;
    int total = num_blocks * 2048;
    int ret = -1;
    if (stream_seek(b->iso_stream, off)) {
        int got = stream_read(b->iso_stream, buf, total);
        ret = got > 0 ? got / 2048 : got;
    }
    mp_mutex_unlock(&b->io_lock);
    return ret;
}

static void bluray_ensure_bdj_env(void)
{
#ifdef _WIN32
    wchar_t exe[MAX_PATH];
    DWORD len = GetModuleFileNameW(NULL, exe, MAX_PATH);
    if (len == 0 || len >= MAX_PATH)
        return;
    wchar_t *slash = wcsrchr(exe, L'\\');
    if (slash)
        *slash = L'\0';

    if (!getenv("JAVA_HOME")) {
        wchar_t jhome[MAX_PATH], jvm[MAX_PATH];
        _snwprintf(jhome, MAX_PATH, L"%s\\jre", exe);
        _snwprintf(jvm, MAX_PATH, L"%s\\bin\\server\\jvm.dll", jhome);
        if (GetFileAttributesW(jvm) == INVALID_FILE_ATTRIBUTES) {
            wcsncpy(jhome, L"C:\\Program Files\\Java\\jdk-21", MAX_PATH - 1);
            jhome[MAX_PATH - 1] = L'\0';
            _snwprintf(jvm, MAX_PATH, L"%s\\bin\\server\\jvm.dll", jhome);
        }
        if (GetFileAttributesW(jvm) != INVALID_FILE_ATTRIBUTES) {
            SetEnvironmentVariableW(L"JAVA_HOME", jhome);
            _wputenv_s(L"JAVA_HOME", jhome);
        }
    }
    if (!getenv("LIBBLURAY_CP")) {
        wchar_t cp[MAX_PATH];
        _snwprintf(cp, MAX_PATH, L"%s\\libbluray-j2se-1.4.1.jar", exe);
        if (GetFileAttributesW(cp) != INVALID_FILE_ATTRIBUTES) {
            SetEnvironmentVariableW(L"LIBBLURAY_CP", cp);
            _wputenv_s(L"LIBBLURAY_CP", cp);
        }
    }
#endif
}

static void bluray_argb_lock(BD_ARGB_BUFFER *buf)
{
    // Locking is handled around BD_ARGB_OVERLAY_INIT/FLUSH/CLOSE in callback
    (void)buf;
}

static void bluray_argb_unlock(BD_ARGB_BUFFER *buf)
{
    (void)buf;
}

static void bluray_argb_overlay_cb(void *handle, const BD_ARGB_OVERLAY *ov)
{
    struct bluray_priv_s *b = handle;
    if (!b || !ov)
        return;
    mp_mutex_lock(&b->ov_lock);
    if (ov->cmd == BD_ARGB_OVERLAY_INIT) {
        int w = ov->w > 0 ? ov->w : 1920;
        int h = ov->h > 0 ? ov->h : 1080;
        if (b->argb_buf.width != w || b->argb_buf.height != h) {
            for (int i = 0; i < 4; i++) {
                free(b->argb_buf.buf[i]);
                b->argb_buf.buf[i] = NULL;
            }
            b->argb_buf.width = w;
            b->argb_buf.height = h;
        }
        if (ov->plane < 4 && !b->argb_buf.buf[ov->plane]) {
            b->argb_buf.buf[ov->plane] = calloc((size_t)w * h, sizeof(uint32_t));
        }
        b->overlay_visible = true;
        MP_INFO(b, "BD-J ARGB INIT plane=%d %dx%d\n", ov->plane, w, h);
    } else if (ov->cmd == BD_ARGB_OVERLAY_CLOSE) {
        MP_INFO(b, "BD-J ARGB CLOSE plane=%d\n", ov->plane);
        if (ov->plane < 4 && b->argb_buf.buf[ov->plane]) {
            memset(b->argb_buf.buf[ov->plane], 0,
                   (size_t)b->argb_buf.width * b->argb_buf.height * sizeof(uint32_t));
        }
        b->overlay_visible = (b->argb_buf.buf[0] != NULL || b->argb_buf.buf[1] != NULL);
        b->overlay_dirty = true;
        b->ov_change_id++;
    } else if (ov->cmd == BD_ARGB_OVERLAY_FLUSH) {
        b->overlay_visible = true;
        b->overlay_dirty = true;
        b->ov_change_id++;
        if (b->ov_change_id <= 5)
            MP_INFO(b, "BD-J ARGB FLUSH plane=%d id=%d\n", ov->plane, b->ov_change_id);
    }
    mp_mutex_unlock(&b->ov_lock);
}

static void bluray_overlay_cb(void *handle, const BD_OVERLAY *ov)
{
    struct bluray_priv_s *b = handle;
    if (!b || !ov)
        return;
    mp_mutex_lock(&b->ov_lock);
    if (ov->cmd == BD_OVERLAY_INIT) {
        int w = ov->w > 0 ? ov->w : 1920;
        int h = ov->h > 0 ? ov->h : 1080;
        if (b->argb_buf.width != w || b->argb_buf.height != h) {
            for (int i = 0; i < 4; i++) {
                free(b->argb_buf.buf[i]);
                b->argb_buf.buf[i] = NULL;
            }
            b->argb_buf.width = w;
            b->argb_buf.height = h;
        }
        if (ov->plane < 2 && !b->argb_buf.buf[ov->plane])
            b->argb_buf.buf[ov->plane] = calloc((size_t)w * h, sizeof(uint32_t));
    } else if (ov->cmd == BD_OVERLAY_CLEAR && ov->plane < 2 && b->argb_buf.buf[ov->plane]) {
        memset(b->argb_buf.buf[ov->plane], 0,
               (size_t)b->argb_buf.width * b->argb_buf.height * sizeof(uint32_t));
        b->overlay_dirty = true;
        b->ov_change_id++;
    } else if (ov->cmd == BD_OVERLAY_CLOSE && ov->plane < 2 && b->argb_buf.buf[ov->plane]) {
        memset(b->argb_buf.buf[ov->plane], 0,
               (size_t)b->argb_buf.width * b->argb_buf.height * sizeof(uint32_t));
        b->overlay_dirty = true;
        b->ov_change_id++;
    } else if (ov->cmd == BD_OVERLAY_DRAW && ov->plane < 2 && ov->img && ov->palette) {
        if (!b->argb_buf.buf[ov->plane]) {
            b->argb_buf.width = b->argb_buf.width ? b->argb_buf.width : 1920;
            b->argb_buf.height = b->argb_buf.height ? b->argb_buf.height : 1080;
            b->argb_buf.buf[ov->plane] = calloc((size_t)b->argb_buf.width * b->argb_buf.height, sizeof(uint32_t));
        }
        uint32_t *dst = b->argb_buf.buf[ov->plane];
        int bw = b->argb_buf.width, bh = b->argb_buf.height;
        if (dst && bw > 0 && bh > 0) {
            uint32_t pal[256];
            for (int i = 0; i < 256; i++) {
                int y = ov->palette[i].Y - 16;
                int cr = ov->palette[i].Cr - 128;
                int cb = ov->palette[i].Cb - 128;
                uint8_t a = ov->palette[i].T;
                int r = (298 * y + 409 * cr + 128) >> 8;
                int g = (298 * y - 100 * cb - 208 * cr + 128) >> 8;
                int bl = (298 * y + 516 * cb + 128) >> 8;
                r = r < 0 ? 0 : (r > 255 ? 255 : r);
                g = g < 0 ? 0 : (g > 255 ? 255 : g);
                bl = bl < 0 ? 0 : (bl > 255 ? 255 : bl);
                r = (r * a) / 255; g = (g * a) / 255; bl = (bl * a) / 255;
                pal[i] = ((uint32_t)a << 24) | ((uint32_t)r << 16) | ((uint32_t)g << 8) | bl;
            }
            int x = ov->x, y = ov->y, idx = 0;
            for (int row = 0; row < ov->h && (ov->y + row) < bh; ) {
                uint16_t len = ov->img[idx].len;
                uint16_t col = ov->img[idx].color;
                idx++;
                if (len == 0) {
                    x = ov->x;
                    row++;
                    y = ov->y + row;
                    continue;
                }
                uint32_t px = col < 256 ? pal[col] : 0;
                for (uint16_t k = 0; k < len; k++) {
                    if (x >= 0 && x < bw && y >= 0 && y < bh)
                        dst[y * bw + x] = px;
                    x++;
                }
            }
            b->overlay_visible = true;
        }
    } else if (ov->cmd == BD_OVERLAY_FLUSH) {
        b->overlay_visible = true;
        b->overlay_dirty = true;
        b->ov_change_id++;
    }
    mp_mutex_unlock(&b->ov_lock);
}

inline static int play_playlist(struct bluray_priv_s *priv, int playlist)
{
    return bd_select_playlist(priv->bd, playlist);
}

inline static int play_title(struct bluray_priv_s *priv, int title)
{
    return bd_select_title(priv->bd, title);
}

static void bluray_stream_close(stream_t *s)
{
    struct bluray_priv_s *priv = s->priv;
    if (!priv)
        return;

    if (priv->title_info)
        bd_free_title_info(priv->title_info);
    if (priv->bd)
        bd_close(priv->bd);
    if (priv->iso_stream)
        free_stream(priv->iso_stream);
    free(priv->cache);
    free(priv->pending_buf);
    for (int i = 0; i < 4; i++)
        free(priv->argb_buf.buf[i]);
    mp_mutex_destroy(&priv->io_lock);
    mp_mutex_destroy(&priv->ov_lock);
}

static void handle_event(stream_t *s, const BD_EVENT *ev)
{
    struct bluray_priv_s *b = s->priv;
    switch (ev->event) {
    case BD_EVENT_MENU:
        MP_VERBOSE(s, "BD_EVENT_MENU: %u\n", ev->param);
        b->menu_active = ev->param != 0;
        break;
    case BD_EVENT_STILL:
        MP_VERBOSE(s, "BD_EVENT_STILL: %u\n", ev->param);
        break;
    case BD_EVENT_STILL_TIME:
        bd_read_skip_still(b->bd);
        break;
    case BD_EVENT_END_OF_TITLE:
        MP_VERBOSE(s, "BD_EVENT_END_OF_TITLE\n");
        break;
    case BD_EVENT_PLAYLIST:
        MP_VERBOSE(s, "BD_EVENT_PLAYLIST: %d -> %u\n", b->current_playlist, ev->param);
        if (b->current_playlist != -1 && b->current_playlist != (int)ev->param)
            atomic_fetch_add(&b->playlist_gen, 1);
        b->current_playlist = ev->param;
        b->current_title = bd_get_current_title(b->bd);
        if (b->title_info)
            bd_free_title_info(b->title_info);
        b->title_info = bd_get_playlist_info(b->bd, b->current_playlist,
                                             b->current_angle);
        break;
    case BD_EVENT_TITLE: {
        int new_title = (ev->param == BLURAY_TITLE_FIRST_PLAY)
                        ? (int)bd_get_current_title(b->bd) : (int)ev->param;
        MP_VERBOSE(s, "BD_EVENT_TITLE: %d -> %d (param=%u)\n",
                   b->current_title, new_title, ev->param);
        b->current_title = new_title;
        if (b->title_info) {
            bd_free_title_info(b->title_info);
            b->title_info = NULL;
        }
        break;
    }
    case BD_EVENT_ANGLE:
        b->current_angle = ev->param;
        if (b->title_info) {
            bd_free_title_info(b->title_info);
            b->title_info = bd_get_playlist_info(b->bd, b->current_playlist,
                                                 b->current_angle);
        }
        break;
    case BD_EVENT_POPUP:
        break;
#if BLURAY_VERSION >= BLURAY_VERSION_CODE(0, 5, 0)
    case BD_EVENT_DISCONTINUITY:
        break;
#endif
    default:
        MP_TRACE(s, "Unhandled event: %d %d\n", ev->event, ev->param);
        break;
    }
}

static int bluray_stream_fill_buffer(stream_t *s, void *buf, int len)
{
    struct bluray_priv_s *b = s->priv;
    if (b->pending_off < b->pending_len) {
        int avail = b->pending_len - b->pending_off;
        int n = MPMIN(len, avail);
        memcpy(buf, b->pending_buf + b->pending_off, n);
        b->pending_off += n;
        if (b->pending_off >= b->pending_len) {
            b->pending_off = 0;
            b->pending_len = 0;
        }
        return n;
    }

    BD_EVENT event = {0};
    for (int tries = 0; tries < 250; tries++) {
        uint64_t gen_before = atomic_load(&b->playlist_gen);
        int r = bd_read_ext(b->bd, buf, len, &event);
        if (event.event)
            handle_event(s, &event);
        while (bd_get_event(b->bd, &event))
            handle_event(s, &event);
        if (atomic_load(&b->playlist_gen) != gen_before) {
            if (r > 0) {
                if (r > b->pending_cap) {
                    uint8_t *nb = realloc(b->pending_buf, (size_t)r);
                    if (nb) {
                        b->pending_buf = nb;
                        b->pending_cap = r;
                    }
                }
                if (b->pending_buf && b->pending_cap >= r) {
                    memcpy(b->pending_buf, buf, (size_t)r);
                    b->pending_len = r;
                    b->pending_off = 0;
                }
            }
            return 0;
        }
        if (r > 0)
            return r;
        if (r < 0)
            return r;
        if (!b->menu_active && b->cfg_title != BLURAY_MENU_TITLE)
            return 0;
        if (!b->menu_active && tries >= 50)
            return 0;
        if (mp_cancel_test(s->cancel))
            return 0;
        mp_sleep_ns(MP_TIME_MS_TO_NS(20));
    }
    return 0;
}

static int bluray_stream_control(stream_t *s, int cmd, void *arg)
{
    struct bluray_priv_s *b = s->priv;

    switch (cmd) {
    case STREAM_CTRL_GET_NUM_CHAPTERS: {
        const BLURAY_TITLE_INFO *ti = b->title_info;
        if (!ti)
            return STREAM_UNSUPPORTED;
        *((unsigned int *) arg) = ti->chapter_count;
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_CHAPTER_TIME: {
        const BLURAY_TITLE_INFO *ti = b->title_info;
        if (!ti)
            return STREAM_UNSUPPORTED;
        int chapter = *(double *)arg;
        double time = MP_NOPTS_VALUE;
        if (chapter >= 0 || chapter < ti->chapter_count)
            time = BD_TIME_TO_MP(ti->chapters[chapter].start);
        if (time == MP_NOPTS_VALUE)
            return STREAM_ERROR;
        *(double *)arg = time;
        return STREAM_OK;
    }
    case STREAM_CTRL_SET_CURRENT_TITLE: {
        const uint32_t title = *((unsigned int*)arg);
        if (title >= b->num_titles || !play_title(b, title))
            return STREAM_UNSUPPORTED;
        b->current_title = title;
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_CURRENT_TITLE: {
        *((unsigned int *) arg) = b->current_title;
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_NUM_TITLES: {
        *((unsigned int *)arg) = b->num_titles;
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_TIME_LENGTH: {
        const BLURAY_TITLE_INFO *ti = b->title_info;
        if (!ti)
            return STREAM_UNSUPPORTED;
        *((double *) arg) = BD_TIME_TO_MP(ti->duration);
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_CURRENT_TIME: {
        *((double *) arg) = BD_TIME_TO_MP(bd_tell_time(b->bd));
        return STREAM_OK;
    }
    case STREAM_CTRL_SEEK_TO_TIME: {
        double pts = *((double *) arg);
        bd_seek_time(b->bd, BD_TIME_FROM_MP(pts));
        stream_drop_buffers(s);
        // API makes it hard to determine seeking success
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_NUM_ANGLES: {
        const BLURAY_TITLE_INFO *ti = b->title_info;
        if (!ti)
            return STREAM_UNSUPPORTED;
        *((int *) arg) = ti->angle_count;
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_ANGLE: {
        *((int *) arg) = b->current_angle;
        return STREAM_OK;
    }
    case STREAM_CTRL_SET_ANGLE: {
        const BLURAY_TITLE_INFO *ti = b->title_info;
        if (!ti)
            return STREAM_UNSUPPORTED;
        int angle = *((int *) arg);
        if (angle < 0 || angle > ti->angle_count)
            return STREAM_UNSUPPORTED;
        b->current_angle = angle;
        bd_seamless_angle_change(b->bd, angle);
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_TITLE_LENGTH: {
        int title = *(double *)arg;
        if (!b->bd || title < 0 || title >= b->num_titles)
            return STREAM_UNSUPPORTED;
        BLURAY_TITLE_INFO *ti = bd_get_title_info(b->bd, title, 0);
        if (!ti)
            return STREAM_UNSUPPORTED;
        *(double *)arg = BD_TIME_TO_MP(ti->duration);
        bd_free_title_info(ti);
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_TITLE_PLAYLIST: {
        int title = *(double *)arg;
        if (!b->bd || title < 0 || title >= b->num_titles)
            return STREAM_UNSUPPORTED;
        BLURAY_TITLE_INFO *ti = bd_get_title_info(b->bd, title, 0);
        if (!ti)
            return STREAM_UNSUPPORTED;
        *(double *)arg = ti->playlist;
        bd_free_title_info(ti);
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_LANG: {
        const BLURAY_TITLE_INFO *ti = b->title_info;
        if (ti && ti->clip_count) {
            struct stream_lang_req *req = arg;
            BLURAY_STREAM_INFO *si = NULL;
            int count = 0;
            switch (req->type) {
            case STREAM_AUDIO:
                count = ti->clips[0].audio_stream_count;
                si = ti->clips[0].audio_streams;
                break;
            case STREAM_SUB:
                count = ti->clips[0].pg_stream_count;
                si = ti->clips[0].pg_streams;
                break;
            }
            for (int n = 0; n < count; n++) {
                BLURAY_STREAM_INFO *i = &si[n];
                if (i->pid == req->id) {
                    snprintf(req->name, sizeof(req->name), "%.4s", i->lang);
                    return STREAM_OK;
                }
            }
        }
        return STREAM_ERROR;
    }
    case STREAM_CTRL_GET_DISC_NAME: {
        const struct meta_dl *meta = bd_get_meta(b->bd);
        if (!meta || !meta->di_name || !meta->di_name[0])
            break;
        *(char**)arg = talloc_strdup(NULL, meta->di_name);
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_DISC_MENU_ACTIVE: {
        *(int *)arg = b->menu_active ? 1 : 0;
        return STREAM_OK;
    }
    case STREAM_CTRL_DISC_NAV_CMD: {
        struct mp_disc_nav_cmd *nav = arg;
        if (!nav || !nav->action || !b->bd)
            return STREAM_ERROR;
        int64_t pts = bd_tell_time(b->bd);
        const char *a = nav->action;
        if (!strcmp(a, "up"))
            bd_user_input(b->bd, pts, BD_VK_UP);
        else if (!strcmp(a, "down"))
            bd_user_input(b->bd, pts, BD_VK_DOWN);
        else if (!strcmp(a, "left"))
            bd_user_input(b->bd, pts, BD_VK_LEFT);
        else if (!strcmp(a, "right"))
            bd_user_input(b->bd, pts, BD_VK_RIGHT);
        else if (!strcmp(a, "select"))
            bd_user_input(b->bd, pts, BD_VK_ENTER);
        else if (!strcmp(a, "prev"))
            bd_user_input(b->bd, pts, BD_VK_POPUP);
        else if (!strcmp(a, "menu")) {
            if (!bd_play_title(b->bd, BLURAY_TITLE_TOP_MENU)) {
                bd_user_input(b->bd, pts, BD_VK_ROOT_MENU);
                bd_menu_call(b->bd, pts);
            }
        }
        else if (!strcmp(a, "popup"))
            bd_user_input(b->bd, pts, BD_VK_POPUP);
        else if (!strcmp(a, "skip")) {
            uint64_t tsz = bd_get_title_size(b->bd);
            if (tsz > 262144) {
                bd_seek(b->bd, tsz - 262144);
                atomic_store(&b->flush_pending, true);
            }
        }
        else if (!strcmp(a, "mouse-move"))
            bd_mouse_select(b->bd, pts, (uint16_t)nav->x, (uint16_t)nav->y);
        else if (!strcmp(a, "mouse-click")) {
            bd_mouse_select(b->bd, pts, (uint16_t)nav->x, (uint16_t)nav->y);
            bd_user_input(b->bd, pts, BD_VK_MOUSE_ACTIVATE);
        } else
            return STREAM_UNSUPPORTED;
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_DISC_OVERLAY: {
        struct mp_disc_overlay_req *req = arg;
        mp_mutex_lock(&b->ov_lock);
        req->dirty = b->overlay_dirty;
        req->visible = b->overlay_visible;
        req->width = b->argb_buf.width;
        req->height = b->argb_buf.height;
        req->change_id = b->ov_change_id;
        if (b->overlay_dirty && b->overlay_visible && req->bgra &&
            b->argb_buf.width > 0 && b->argb_buf.height > 0) {
            size_t npx = (size_t)b->argb_buf.width * b->argb_buf.height;
            uint32_t *pg = b->argb_buf.buf[0];
            uint32_t *ig = b->argb_buf.buf[1];
            for (size_t i = 0; i < npx; i++) {
                uint32_t p = ig ? ig[i] : 0;
                if ((p >> 24) == 0 && pg)
                    p = pg[i];
                // BD-J ARGB is unpremultiplied or premultiplied; premultiply for SUBBITMAP_BGRA
                uint32_t a = (p >> 24) & 0xff;
                if (a == 0) {
                    req->bgra[i] = 0;
                } else if (a == 255) {
                    req->bgra[i] = p;
                } else {
                    uint32_t r = (((p >> 16) & 0xff) * a) / 255;
                    uint32_t g = (((p >> 8) & 0xff) * a) / 255;
                    uint32_t bl = ((p & 0xff) * a) / 255;
                    req->bgra[i] = (a << 24) | (r << 16) | (g << 8) | bl;
                }
            }
            b->overlay_dirty = false;
        } else if (b->overlay_dirty && !b->overlay_visible) {
            b->overlay_dirty = false;
        }
        mp_mutex_unlock(&b->ov_lock);
        return STREAM_OK;
    }
    case STREAM_CTRL_CHECK_DISC_FLUSH: {
        *(int *)arg = atomic_exchange(&b->flush_pending, false) ? 1 : 0;
        return STREAM_OK;
    }
    case STREAM_CTRL_GET_DISC_GENERATION: {
        *(uint64_t *)arg = atomic_load(&b->playlist_gen);
        return STREAM_OK;
    }
    default:
        break;
    }

    return STREAM_UNSUPPORTED;
}

static const char *aacs_strerr(int err)
{
    switch (err) {
    case AACS_ERROR_CORRUPTED_DISC: return "opening or reading of AACS files failed";
    case AACS_ERROR_NO_CONFIG:      return "missing config file";
    case AACS_ERROR_NO_PK:          return "no matching processing key";
    case AACS_ERROR_NO_CERT:        return "no valid certificate";
    case AACS_ERROR_CERT_REVOKED:   return "certificate has been revoked";
    case AACS_ERROR_MMC_OPEN:       return "MMC open failed (maybe no MMC drive?)";
    case AACS_ERROR_MMC_FAILURE:    return "MMC failed";
    case AACS_ERROR_NO_DK:          return "no matching device key";
    default:                        return "unknown error";
    }
}

static bool check_disc_info(stream_t *s)
{
    struct bluray_priv_s *b = s->priv;
    const BLURAY_DISC_INFO *info = bd_get_disc_info(b->bd);

    // check Blu-ray
    if (!info->bluray_detected) {
        MP_ERR(s, "Given stream is not a Blu-ray.\n");
        return false;
    }

    // check AACS
    if (info->aacs_detected) {
        if (!info->libaacs_detected) {
            MP_ERR(s, "AACS encryption detected but cannot find libaacs.\n");
            return false;
        }
        if (!info->aacs_handled) {
            MP_ERR(s, "AACS error: %s\n", aacs_strerr(info->aacs_error_code));
            return false;
        }
    }

    // check BD+
    if (info->bdplus_detected) {
        if (!info->libbdplus_detected) {
            MP_ERR(s, "BD+ encryption detected but cannot find libbdplus.\n");
            return false;
        }
        if (!info->bdplus_handled) {
            MP_ERR(s, "Cannot decrypt BD+ encryption.\n");
            return false;
        }
    }

    return true;
}

static void select_initial_title(stream_t *s, int title_guess) {
    struct bluray_priv_s *b = s->priv;

    if (b->cfg_title == BLURAY_MENU_TITLE) {
        if (!bd_play(b->bd))
            MP_WARN(s, "Couldn't start Blu-ray menu playback.\n");
        else {
            b->menu_active = true;
            int top_ret = bd_play_title(b->bd, BLURAY_TITLE_TOP_MENU);
            MP_INFO(s, "bd_play_title(TOP_MENU) -> %d\n", top_ret);
        }
        b->current_title = bd_get_current_title(b->bd);
        return;
    }
    if (b->cfg_title == BLURAY_PLAYLIST_TITLE) {
        if (!play_playlist(b, b->cfg_playlist))
            MP_WARN(s, "Couldn't start playlist '%05d'.\n", b->cfg_playlist);
        b->current_title = bd_get_current_title(b->bd);
    } else {
        int title = -1;
        if (b->cfg_title != BLURAY_DEFAULT_TITLE )
            title = b->cfg_title;
        else
            title = title_guess;
        if (title < 0)
            return;

        if (play_title(b, title))
            b->current_title = title;
        else {
            MP_WARN(s, "Couldn't start title '%d'.\n", title);
            b->current_title = bd_get_current_title(b->bd);
        }
    }
}

static int bluray_stream_open_internal(stream_t *s)
{
    struct bluray_priv_s *b = s->priv;

    struct m_config_cache *opts_cache =
        m_config_cache_alloc(s, s->global, &stream_bluray_conf);

    b->opts_cache = opts_cache;
    b->opts = opts_cache->opts;

    int ret = 0;
    char *device = NULL;
    /* find the requested device */
    if (b->cfg_device && b->cfg_device[0]) {
        device = b->cfg_device;
    } else if (b->opts->bluray_device && b->opts->bluray_device[0]) {
        device = b->opts->bluray_device;
    } else {
        device = DEFAULT_OPTICAL_DEVICE;
    }

    if (!device || !device[0]) {
        MP_ERR(s, "No Blu-ray device/location was specified ...\n");
        ret = STREAM_UNSUPPORTED;
        goto err;
    }

    if (!mp_msg_test(s->log, MSGL_DEBUG))
        bd_set_debug_mask(0);

    /* open device */
    b->log = s->log;
    bluray_ensure_bdj_env();
    mp_mutex_init(&b->io_lock);
    mp_mutex_init(&b->ov_lock);
    b->argb_buf.lock = bluray_argb_lock;
    b->argb_buf.unlock = bluray_argb_unlock;

    BLURAY *bd = NULL;
    if (!strncasecmp(device, "http://", 7) || !strncasecmp(device, "https://", 8)) {
        b->iso_stream = stream_create(device, STREAM_READ | STREAM_ORIGIN_NET,
                                      s->cancel, s->global);
        if (b->iso_stream) {
            bd = bd_init();
            if (bd && !bd_open_stream(bd, b, bluray_read_blocks)) {
                bd_close(bd);
                bd = NULL;
            }
        }
    } else {
        char *device_tmp = mp_get_user_path(NULL, s->global, device);
        bd = bd_open(device_tmp, NULL);
        talloc_free(device_tmp);
    }
    if (!bd) {
        MP_ERR(s, "Couldn't open Blu-ray device: %s\n", device);
        ret = STREAM_UNSUPPORTED;
        goto err;
    }
    b->bd = bd;
    if (b->cfg_title == BLURAY_MENU_TITLE) {
        bd_register_argb_overlay_proc(bd, b, bluray_argb_overlay_cb, &b->argb_buf);
        bd_register_overlay_proc(bd, b, bluray_overlay_cb);
    }

    if (!check_disc_info(s)) {
        ret = STREAM_UNSUPPORTED;
        goto err;
    }

    /* check for available titles on disc */
    b->num_titles = bd_get_titles(bd, TITLES_RELEVANT, 0);
    if (!b->num_titles) {
        MP_ERR(s, "Can't find any Blu-ray-compatible title here.\n");
        ret = STREAM_UNSUPPORTED;
        goto err;
    }

    MP_INFO(s, "List of available titles:\n");

    /* parse titles information */
    for (int i = 0; i < b->num_titles; i++) {
        /* the information we're accessing (duration, playlist, angle count)
         * doesn't depend on the angle */
        BLURAY_TITLE_INFO *ti = bd_get_title_info(bd, i, 0);
        if (!ti)
            continue;

        char *time = mp_format_time(ti->duration / 90000, false);
        MP_INFO(s, "idx: %3d duration: %s angles: %2d (playlist: %05d.mpls)\n",
                    i, time, ti->angle_count, ti->playlist);
        talloc_free(time);

        bd_free_title_info(ti);
    }

    // these should be set before any callback
    b->current_angle = -1;
    b->current_title = -1;
    b->current_playlist = -1;

    // initialize libbluray event queue
    bd_get_event(bd, NULL);

    select_initial_title(s, bd_get_main_title(bd));

    if (!bd_select_angle(bd, b->opts->angle - 1))
        MP_WARN(s, "Couldn't select angle '%d'.\n", b->opts->angle - 1);

    b->current_angle = bd_get_current_angle(bd);

    s->fill_buffer = bluray_stream_fill_buffer;
    s->close       = bluray_stream_close;
    s->control     = bluray_stream_control;
    s->priv        = b;
    s->demuxer     = "+disc";

    MP_VERBOSE(s, "Blu-ray successfully opened.\n");

    return STREAM_OK;

err:
    bluray_stream_close(s);
    return ret;
}

static int bluray_stream_open(stream_t *s)
{
    struct bluray_priv_s *b = talloc_zero(s, struct bluray_priv_s);
    s->priv = b;

    bstr title, bdevice, rest = { .len = 0 };
    bstr_split_tok(bstr0(s->path), "/", &title, &bdevice);

    b->cfg_title = BLURAY_DEFAULT_TITLE;

    struct MPOpts *opts = mp_get_config_group(s, s->global, &mp_opt_root);
    int edition_id = opts->edition_id;
    talloc_free(opts);

    if (edition_id >= 0) {
        b->cfg_title = edition_id;
    } else if (bstr_equals0(title, "longest") || bstr_equals0(title, "first")) {
        b->cfg_title = BLURAY_DEFAULT_TITLE;
    } else if (bstr_equals0(title, "menu")) {
        b->cfg_title = BLURAY_MENU_TITLE;
    } else if (bstr_equals0(title, "mpls")) {
        bstr_split_tok(bdevice, "/", &title, &bdevice);
        long long pl = bstrtoll(title, &rest, 10);
        if (rest.len) {
            MP_ERR(s, "number expected: '%.*s'\n", BSTR_P(rest));
            return STREAM_ERROR;
        } else if (pl < 0 || 99999 < pl) {
            MP_ERR(s, "invalid playlist: '%.*s', must be in the range 0-99999\n",
                            BSTR_P(title));
            return STREAM_ERROR;
        }
        b->cfg_playlist = pl;
        b->cfg_title    = BLURAY_PLAYLIST_TITLE;
    } else if (title.len) {
        long long t = bstrtoll(title, &rest, 10);
        if (rest.len) {
            MP_ERR(s, "number expected: '%.*s'\n", BSTR_P(rest));
            return STREAM_ERROR;
        } else if (t < 0 || 99999 < t) {
            MP_ERR(s, "invalid title: '%.*s', must be in the range 0-99999\n",
                            BSTR_P(title));
            return STREAM_ERROR;
        }
        b->cfg_title = t;
    }

    b->cfg_device = bstrto0(b, bdevice);

    return bluray_stream_open_internal(s);
}

const stream_info_t stream_info_bluray = {
    .name = "bd",
    .open = bluray_stream_open,
    .protocols = (const char*const[]){ "bd", "br", "bluray", NULL },
    .stream_origin = STREAM_ORIGIN_UNSAFE,
};

static bool check_bdmv(const char *path)
{
    if (strcasecmp(mp_basename(path), "MovieObject.bdmv"))
        return false;

    FILE *temp = fopen(path, "rb");
    if (!temp)
        return false;

    char data[50];
    bool ret = false;

    if (fread(data, 50, 1, temp) == 1) {
        bstr bdata = {data, 50};
        ret = bstr_startswith0(bdata, "MOBJ0100") || // AVCHD
              bstr_startswith0(bdata, "MOBJ0200") || // Blu-ray
              bstr_startswith0(bdata, "MOBJ0300");   // UHD BD
    }

    fclose(temp);
    return ret;
}

// Destructively remove the current trailing path component.
static void remove_prefix(char *path)
{
    size_t len = strlen(path);
#if HAVE_DOS_PATHS
    const char *seps = "/\\";
#else
    const char *seps = "/";
#endif
    while (len > 0 && !strchr(seps, path[len - 1]))
        len--;
    while (len > 0 && strchr(seps, path[len - 1]))
        len--;
    path[len] = '\0';
}

static int bdmv_dir_stream_open(stream_t *stream)
{
    struct bluray_priv_s *priv = talloc_ptrtype(stream, priv);
    stream->priv = priv;
    struct MPOpts *opts = mp_get_config_group(NULL, stream->global, &mp_opt_root);
    *priv = (struct bluray_priv_s){
        .cfg_title = opts->edition_id >= 0 ? opts->edition_id : BLURAY_DEFAULT_TITLE,
    };
    talloc_free(opts);

    if (!stream->access_references)
        goto unsupported;

    char *path = mp_file_get_path(priv, bstr0(stream->url));
    if (!path)
        goto unsupported;

    // We allow the path to point to a directory containing BDMV/, a
    // directory containing MovieObject.bdmv, or that file itself.
    if (!check_bdmv(path)) {
        // On UNIX, just assume the filename has always this case.
        char *npath = mp_path_join(priv, path, "MovieObject.bdmv");
        if (!check_bdmv(npath)) {
            npath = mp_path_join(priv, path, "BDMV/MovieObject.bdmv");
            if (!check_bdmv(npath))
                goto unsupported;
        }
        path = npath;
    }

    // Go up by 2 levels.
    remove_prefix(path);
    remove_prefix(path);
    priv->cfg_device = path;
    if (strlen(priv->cfg_device) <= 1)
        goto unsupported;

    MP_INFO(stream, "BDMV detected. Redirecting to bluray://\n");
    return bluray_stream_open_internal(stream);

unsupported:
    talloc_free(priv);
    stream->priv = NULL;
    return STREAM_UNSUPPORTED;
}

const stream_info_t stream_info_bdmv_dir = {
    .name = "bdmv/bluray",
    .open = bdmv_dir_stream_open,
    .protocols = (const char*const[]){ "file", "", NULL },
    .stream_origin = STREAM_ORIGIN_UNSAFE,
};
