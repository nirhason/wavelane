// sc_core.h — the C ABI between the Swift control plane and the realtime core.
//
// Rules for everything declared SC_REALTIME:
//   no locks, no allocation, no Swift/Objective-C, no logging, no syscalls.
#ifndef SC_CORE_H
#define SC_CORE_H

#include <CoreAudio/AudioHardware.h>
#include <stdint.h>

#ifdef __cplusplus
#define SC_REALTIME [[clang::nonblocking]]
extern "C" {
#else
#define SC_REALTIME
#endif

// Pointers are non-null unless marked otherwise.
#pragma clang assume_nonnull begin

/// Bumped whenever the ABI below changes incompatibly.
uint32_t sc_core_abi_version(void);

/// A gain that glides linearly to its target so volume changes never click.
typedef struct sc_gain_ramp {
    float current;
    float target;
    float step;      // per-frame increment while ramping
    uint32_t remaining; // frames left in the current ramp
} sc_gain_ramp;

/// Not realtime: call from the control side before IO starts.
void sc_gain_ramp_init(sc_gain_ramp *ramp, float initial_gain);

/// Realtime-safe: retarget the ramp over `ramp_frames` frames (0 = jump).
void sc_gain_ramp_set_target(sc_gain_ramp *ramp, float target_gain,
                             uint32_t ramp_frames) SC_REALTIME;

/// Realtime-safe: apply the ramp in place to an interleaved buffer.
void sc_gain_ramp_process(sc_gain_ramp *ramp, float *interleaved,
                          uint32_t frames, uint32_t channels) SC_REALTIME;

// ---------------------------------------------------------------------------
// Strip: one stream of audio with a gain, a NaN guard and meters. It is the
// whole realtime path of a session: tap in, device out.

typedef struct sc_strip sc_strip;

typedef struct sc_strip_stats {
    uint64_t callbacks;      // IO cycles processed; the watchdog's heartbeat
    uint64_t frames;
    float input_peak;        // peak since the previous read, then reset
    float output_peak;
    uint32_t nan_guard_hits; // samples replaced because they were NaN or Inf
} sc_strip_stats;

/// Not realtime. A new strip has gain 1.0.
sc_strip *_Nullable sc_strip_create(double sample_rate);

/// Not realtime. Call only after the IOProc using this strip has been stopped
/// and destroyed.
void sc_strip_destroy(sc_strip *strip);

/// Any thread. Takes effect on the next IO cycle, with a 10 ms ramp.
void sc_strip_set_gain(sc_strip *strip, float gain);

/// Not realtime. Call only while no IOProc is running on this strip. Sets the
/// gain at once, with no ramp: reset to 0 before starting IO and the first
/// audible cycle fades in from silence.
void sc_strip_reset_gain(sc_strip *strip, float gain);

/// Any non-realtime thread; lock-free. Peaks reset on read.
void sc_strip_read_stats(sc_strip *strip, sc_strip_stats *out);

/// Realtime-safe. Interleaved buffers. Output channel c takes input channel
/// c % in_channels; a NULL input or zero input channels writes silence.
void sc_strip_process(sc_strip *strip, const float *_Nullable in,
                      uint32_t in_channels,
                      float *out, uint32_t out_channels,
                      uint32_t frames) SC_REALTIME;

/// Realtime-safe. An AudioDeviceIOProc: pass it to AudioDeviceCreateIOProcID
/// with the sc_strip* as client data. Renders input buffer 0 into output
/// buffer 0 (both interleaved Float32) and silences any other output buffer.
OSStatus sc_strip_ioproc(AudioObjectID device, const AudioTimeStamp *now,
                         const AudioBufferList *input,
                         const AudioTimeStamp *input_time,
                         AudioBufferList *output,
                         const AudioTimeStamp *output_time,
                         void *_Nullable strip) SC_REALTIME;

#pragma clang assume_nonnull end

#ifdef __cplusplus
}
#endif

#endif // SC_CORE_H
