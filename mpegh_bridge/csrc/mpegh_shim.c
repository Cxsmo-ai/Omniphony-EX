#include <stdlib.h>
#include <string.h>
#include <stdint.h>
#include <stdio.h>
#ifdef _WIN32
#include <malloc.h>
#endif

#include "impeghd_type_def.h"
#include "impeghd_api.h"
#include "impeghd_config_params.h"
#include "impeghd_memory_standards.h"
#include "impeghd_error_codes.h"

#define EXT_REN_MD_CAP 4096
#define EXT_REN_PCM_CAP (1024 * 32 * 4)

static pVOID shim_malloc(UWORD32 size, UWORD32 alignment) {
    size_t sz = size ? (size_t)size : 1;
    size_t align = alignment > 16 ? (size_t)alignment : 16;
#ifdef _WIN32
    void *p = _aligned_malloc(sz, align);
    if (p) memset(p, 0, sz);
    return p;
#else
    (void)align;
    return calloc(1, sz);
#endif
}

static VOID shim_free(pVOID ptr) {
#ifdef _WIN32
    _aligned_free(ptr);
#else
    free(ptr);
#endif
}

typedef struct {
    ia_mpeghd_api_struct api;
    uint8_t ch_md_buf[EXT_REN_MD_CAP];
    uint8_t oam_md_buf[EXT_REN_MD_CAP];
    uint8_t hoa_md_buf[EXT_REN_MD_CAP];
    uint8_t pcm_buf[EXT_REN_PCM_CAP];
    int created;
    int init_done;
    int raw_mode;
} mpegh_shim_t;

typedef struct {
    int32_t err;
    int32_t init_done;
    int32_t bytes_consumed;
    int32_t sample_rate;
    int32_t num_chan;
    int32_t ch_data_present;
    int32_t ch_md_len;
    int32_t oam_data_present;
    int32_t oam_md_len;
    int32_t hoa_data_present;
    int32_t hoa_md_len;
    int32_t pcm_len;
    int32_t cicp_index;
} mpegh_step_result_t;

void *mpegh_shim_create(int raw_mode) {
    mpegh_shim_t *s = (mpegh_shim_t *)calloc(1, sizeof(mpegh_shim_t));
    if (!s) return NULL;
    s->raw_mode = raw_mode ? 1 : 0;

    ia_input_config *in = &s->api.input_config;
    ia_output_config *out = &s->api.output_config;

    in->ui_mhas_flag = raw_mode ? 0 : 1;
    in->ui_raw_flag = raw_mode ? 1 : 0;
    in->ui_pcm_wd_sz = 24;
    in->ui_cicp_layout_idx = 19; /* valid fallback CICP 7.1.4 so internal renderer doesn't error when extrn_rend_flag=1 */
    in->ui_effect = IMPEGHD_CONFIG_PARAM_EFFECT_TYPE_DFLT_VAL;
    in->i_preset_id = IMPEGHD_CONFIG_PARAM_PRESET_ID_DFLT_VAL;
    in->extrn_rend_flag = 1;
    in->ptr_ext_ren_ch_data_buf = s->ch_md_buf;
    in->ptr_ext_ren_oam_data_buf = s->oam_md_buf;
    in->ptr_ext_ren_hoa_data_buf = s->hoa_md_buf;
    in->ptr_ext_ren_pcm_buf = s->pcm_buf;

    out->malloc_mpegh = &shim_malloc;
    out->free_mpegh = &shim_free;

    IA_ERRORCODE err = ia_mpegh_dec_create((pVOID)in, (pVOID)out);
    if (err != IA_MPEGH_DEC_NO_ERROR) {
        free(s);
        return NULL;
    }
    s->created = 1;
    return s;
}

void mpegh_shim_destroy(void *handle) {
    mpegh_shim_t *s = (mpegh_shim_t *)handle;
    if (!s) return;
    if (s->created) {
        ia_mpegh_dec_delete((pVOID)&s->api.output_config);
    }
    free(s);
}

uint32_t mpegh_shim_input_cap(void *handle) {
    mpegh_shim_t *s = (mpegh_shim_t *)handle;
    if (!s) return 0;
    return (uint32_t)s->api.output_config.ui_inp_buf_size;
}

const uint8_t *mpegh_shim_ch_md(void *handle) {
    return ((mpegh_shim_t *)handle)->ch_md_buf;
}

const uint8_t *mpegh_shim_oam_md(void *handle) {
    return ((mpegh_shim_t *)handle)->oam_md_buf;
}

const uint8_t *mpegh_shim_hoa_md(void *handle) {
    return ((mpegh_shim_t *)handle)->hoa_md_buf;
}

const uint8_t *mpegh_shim_pcm(void *handle) {
    return ((mpegh_shim_t *)handle)->pcm_buf;
}

mpegh_step_result_t mpegh_shim_step(void *handle, const uint8_t *data, int32_t len) {
    mpegh_step_result_t r;
    memset(&r, 0, sizeof(r));
    mpegh_shim_t *s = (mpegh_shim_t *)handle;
    if (!s || !s->created) {
        r.err = -1;
        return r;
    }
    ia_input_config *in = &s->api.input_config;
    ia_output_config *out = &s->api.output_config;
    uint8_t *inp_buf = (uint8_t *)out->mem_info_table[IA_MEMTYPE_INPUT].mem_ptr;
    int32_t cap = (int32_t)out->ui_inp_buf_size;
    int32_t copy_len = len < cap ? len : cap;
    if (copy_len > 0 && data) {
        memcpy(inp_buf, data, (size_t)copy_len);
    }
    in->num_inp_bytes = copy_len;
    out->i_bytes_consumed = 0;
    out->pcm_payload_length = 0;
    out->ch_md_payload_length = 0;
    out->oam_md_payload_length = 0;
    out->hoa_md_payload_length = 0;

    IA_ERRORCODE err;
    if (!s->init_done) {
        err = ia_mpegh_dec_init(out->pv_ia_process_api_obj, (pVOID)in, (pVOID)out);
        if (out->ui_init_done) {
            s->init_done = 1;
        }
    } else {
        err = ia_mpegh_dec_execute(out->pv_ia_process_api_obj, (pVOID)in, (pVOID)out);
    }

    r.err = (int32_t)err;
    r.init_done = s->init_done;
    r.bytes_consumed = out->i_bytes_consumed;
    r.sample_rate = out->i_samp_freq;
    r.num_chan = out->i_num_chan;
    r.ch_data_present = out->ch_data_present;
    r.ch_md_len = out->ch_md_payload_length;
    r.oam_data_present = out->oam_data_present;
    r.oam_md_len = out->oam_md_payload_length;
    r.hoa_data_present = out->hoa_data_present;
    r.hoa_md_len = out->hoa_md_payload_length;
    r.pcm_len = out->pcm_payload_length;
    r.cicp_index = out->cicp_index;
    return r;
}
