//  dsp_core.h — SoundMaXXer realtime engine (C, no allocation or locks on the render path).
//
//  Render path, all at the output device's sample rate:
//
//    link (48 kHz, interleaved) ─► jitter buffer + drift-correcting sinc resampler
//      ─► biquad cascade (crossfaded on every change) ─► preamp gain ─► lookahead limiter
//
//  Parameters are handed from one writer thread (the UI) to the render thread through a
//  lock-free triple buffer. Meters go the other way through atomics.

#ifndef SMX_DSP_CORE_H
#define SMX_DSP_CORE_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define SMX_MAX_BIQUADS 256  // 8 layers × 32 bands

/// Normalised biquad (a0 == 1), transposed direct form II, double precision.
typedef struct {
    double b0, b1, b2, a1, a2;
} smx_biquad;

typedef struct {
    uint32_t count;                          ///< sections in use; 0 = flat
    smx_biquad sections[SMX_MAX_BIQUADS];
    float gain;                              ///< linear preamp, applied after the filters
    int32_t limiter;                         ///< 1 = lookahead limiter on
    float ceiling;                           ///< limiter ceiling, linear
} smx_params;

typedef struct {
    float inPeak;        ///< max |x| entering the EQ since the last reset
    float eqPeak;        ///< max |y| after the filters, before the preamp
    float outPeak;       ///< max |y| leaving the engine
    float minGain;       ///< lowest limiter gain (1 = no reduction)
    uint32_t underruns;  ///< times the jitter buffer ran dry (total)
    float bufferedMs;    ///< smoothed jitter-buffer fill
    float targetMs;      ///< current jitter-buffer target
    float driftPPM;      ///< current resampling correction
    int32_t receiving;   ///< 1 while audio is flowing from the link
} smx_meters;

/// Source callbacks (called on the render thread). Frames are stereo interleaved.
typedef uint32_t (*smx_pull_fn)(void *ctx, float *interleaved, uint32_t frames);
typedef uint32_t (*smx_avail_fn)(void *ctx);
typedef void (*smx_discard_fn)(void *ctx, uint32_t frames);

typedef struct smx_engine smx_engine;

/// `inRate` is the link rate (48000), `outRate` the device rate. `maxFrames` is a hint;
/// longer renders are split internally.
smx_engine *smx_create(double inRate, double outRate, uint32_t maxFrames);
void smx_destroy(smx_engine *e);

/// Call before rendering starts.
void smx_set_source(smx_engine *e, smx_pull_fn pull, smx_avail_fn avail,
                     smx_discard_fn discard, void *ctx);

/// Single writer, any thread. The newest set wins; the render thread crossfades to it.
void smx_set_params(smx_engine *e, const smx_params *p);

/// 1 = output silence (used when the app's own output loops back into the virtual device).
void smx_set_muted(smx_engine *e, int32_t muted);

/// Render thread: pull from the source, resample, process, write planar L/R.
void smx_render(smx_engine *e, float *outL, float *outR, uint32_t frames);

/// Render thread or tests: process already-resampled planar audio in place.
void smx_process(smx_engine *e, float *l, float *r, uint32_t frames);

/// Any thread. `reset` = 1 clears the peak maxima after reading them.
void smx_read_meters(smx_engine *e, smx_meters *out, int32_t reset);

/// Lookahead of the limiter in output frames (reported latency).
uint32_t smx_limiter_latency(const smx_engine *e);

// ---- Resampler (exposed for tests) ----

typedef struct smx_resampler smx_resampler;
smx_resampler *smx_resampler_create(double inRate, double outRate, uint32_t maxIn);
void smx_resampler_destroy(smx_resampler *rs);
void smx_resampler_reset(smx_resampler *rs);
/// Input frames that must be pushed before producing `outFrames` at `ratio`
/// (input frames per output frame).
uint32_t smx_resampler_needed(const smx_resampler *rs, uint32_t outFrames, double ratio);
/// Push interleaved stereo input.
void smx_resampler_push(smx_resampler *rs, const float *interleaved, uint32_t frames);
/// Produce `outFrames` planar frames. Requires smx_resampler_needed() frames pushed first.
void smx_resampler_pull(smx_resampler *rs, float *l, float *r, uint32_t outFrames, double ratio);
/// Group delay in input frames.
uint32_t smx_resampler_latency(const smx_resampler *rs);

#ifdef __cplusplus
}
#endif

#endif
