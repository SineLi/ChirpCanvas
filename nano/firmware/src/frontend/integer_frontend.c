/* BirdNET batch-one fixed-point frontend. Generated tables contain no floats.
 * Input: 96000 mono PCM samples, Q23 in int32_t. Output: NCHW INT8.
 * FFT divides by two at each of 11 stages; no FP arithmetic at runtime.
 * Not a CMSIS-DSP implementation: this portable radix-two reference allows
 * accuracy and CPU timing to be reproduced before a target-specific port.
 */
#include <stdint.h>
#include <stdlib.h>
#include <limits.h>
#include "integer_frontend_tables.h"

typedef struct {
    int32_t re[2048], im[2048];
    uint64_t power[1025];
    int32_t db[128][188];
} frontend_workspace;

static int64_t round_shift(int64_t x, int n) {
    int64_t half = (int64_t)1 << (n-1);
#ifdef BIRDNET_BRANCHLESS_ROUND
    /* GCC/Clang on Cortex-M and x86 use arithmetic signed right shifts.
     * This is the same nearest, ties-away-from-zero rounding without an
     * unpredictable sign branch in each FFT butterfly.
     */
    return (x + half - (x < 0)) >> n;
#else
    return x >= 0 ? (x+half) >> n : -((-x+half) >> n);
#endif
}

/* A 12-bit mantissa table gives log2 in Q16. */
static int32_t log_db(uint64_t x, uint64_t floor_energy) {
    if (x < floor_energy) x = floor_energy;
    int exponent = 63 - __builtin_clzll(x);
    uint64_t mantissa = exponent >= 12 ? x >> (exponent-12) : x << (12-exponent);
    int64_t log2_q16 = ((int64_t)exponent << 16) + log2_lut[mantissa-4096];
    return (int32_t)round_shift(log2_q16 * 197283, 16);
}

void *birdnet_frontend_create(void) { return calloc(1, sizeof(frontend_workspace)); }
void birdnet_frontend_destroy(void *workspace) { free(workspace); }
uint32_t birdnet_frontend_workspace_bytes(void) { return sizeof(frontend_workspace); }

int birdnet_frontend_run(void *handle, const int32_t *pcm, int8_t *output,
                         const int32_t *gain_q20, const int32_t *offset_q20) {
    if (!handle || !pcm || !output) return -1;
    frontend_workspace *w = (frontend_workspace *)handle;
    int32_t maximum = INT32_MIN;
    for (int frame=0; frame<188; ++frame) {
        for (int i=0; i<2048; ++i) {
            int sample = frame*512 + i - 1024;
            /* torch.stft center=True with reflection padding, excluding edge. */
            if (sample < 0) sample = -sample;
            if (sample >= 96000) sample = 191998-sample;
            if (pcm[sample] < -8388608 || pcm[sample] > 8388607) return -2;
            /* Widen Q23 PCM to Q30 before FFT to preserve quiet-frequency bins. */
            w->re[bit_reverse[i]] = (int32_t)round_shift((int64_t)pcm[sample]*128*hann_q30[i],30);
            w->im[bit_reverse[i]] = 0;
        }
        for (int size=2; size<=2048; size*=2) {
            int half=size/2, step=2048/size;
            for (int base=0; base<2048; base+=size) {
                for (int j=0; j<half; ++j) {
                    int a=base+j, b=a+half, k=j*step;
                    int64_t tr=round_shift((int64_t)w->re[b]*cos_q30[k]-(int64_t)w->im[b]*sin_q30[k],30);
                    int64_t ti=round_shift((int64_t)w->re[b]*sin_q30[k]+(int64_t)w->im[b]*cos_q30[k],30);
                    int32_t ar=w->re[a], ai=w->im[a];
                    w->re[a]=(int32_t)round_shift(ar+tr,1); w->im[a]=(int32_t)round_shift(ai+ti,1);
                    w->re[b]=(int32_t)round_shift(ar-tr,1); w->im[b]=(int32_t)round_shift(ai-ti,1);
                }
            }
        }
        uint64_t total_power=0;
        for (int bin=0; bin<=1024; ++bin) {
            w->power[bin]=(uint64_t)((int64_t)w->re[bin]*w->re[bin]+(int64_t)w->im[bin]*w->im[bin]);
            total_power+=w->power[bin];
        }
        /* Bound each weighted sum by total_power * maximum mel coefficient.
         * Block scaling prevents uint64 overflow while quiet frames retain
         * their extra precision. The dB correction restores the exact scale.
         */
        int power_shift=total_power ? 64-__builtin_clzll(total_power)+12-62 : 0;
        if (power_shift<0) power_shift=0;
        uint64_t floor_energy=(1801440ULL + ((1ULL<<power_shift)/2))>>power_shift;
        for (int mel=0; mel<128; ++mel) {
            uint64_t energy=0;
            for (int j=mel_offsets[mel]; j<mel_offsets[mel+1]; ++j)
                energy += (w->power[mel_bins[j]]>>power_shift) * mel_q16[j];
            int32_t value=log_db(energy,floor_energy)+power_shift*197283;
            w->db[mel][frame]=value;
            if (value>maximum) maximum=value;
        }
    }
    int32_t floor_db=maximum-100*65536, low=INT32_MAX, high=INT32_MIN;
    /* First apply top_db using all bands, then discard 1 low / 2 high bands. */
    for (int mel=1; mel<126; ++mel) for (int t=0; t<188; ++t) {
        int32_t value=w->db[mel][t];
        if (value<floor_db) value=floor_db;
        w->db[mel][t]=value;
        if (value<low) low=value;
        if (value>high) high=value;
    }
    for (int y=0; y<224; ++y) for (int x=0; x<281; ++x) {
        int y0=125-y_indices[y], y1=y0>1 ? y0-1 : 1;
        int x0=x_indices[x], x1=x0<187 ? x0+1 : 187;
        int32_t v0=(int32_t)round_shift((int64_t)w->db[y0][x0]*(32768-x_weights[x])+(int64_t)w->db[y0][x1]*x_weights[x],15);
        int32_t v1=(int32_t)round_shift((int64_t)w->db[y1][x0]*(32768-x_weights[x])+(int64_t)w->db[y1][x1]*x_weights[x],15);
        int32_t value=(int32_t)round_shift((int64_t)v0*(32768-y_weights[y])+(int64_t)v1*y_weights[y],15);
        int64_t gray = high>low ? (((int64_t)(high-value)<<16)+(high-low)/2)/(high-low) : 0;
        for (int c=0;c<3;++c) {
            int64_t q=round_shift(gray*gain_q20[c]+((int64_t)offset_q20[c]*65536),36);
            if (q<-128) q=-128;
            if (q>127) q=127;
            output[c*224*281+y*281+x]=(int8_t)q;
        }
    }
    return 0;
}
