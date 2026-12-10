// sc_core.h — the C ABI between the Swift control plane and the realtime core.
//
// Rules for everything declared SC_REALTIME:
//   no locks, no allocation, no Swift/Objective-C, no logging, no syscalls.
#ifndef SC_CORE_H
#define SC_CORE_H

#include <stdint.h>

#ifdef __cplusplus
#define SC_REALTIME [[clang::nonblocking]]
extern "C" {
#else
#define SC_REALTIME
#endif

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

#ifdef __cplusplus
}
#endif

#endif // SC_CORE_H
