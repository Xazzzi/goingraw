#pragma once
#include "gr.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct gr_xr gr_xr;

typedef struct gr_pose {
    float orientation[4]; // x, y, z, w
    float position[3];
} gr_pose;

typedef struct gr_view {
    gr_pose pose;
    float fov[4]; // angles: left, right, up, down
} gr_view;

typedef struct gr_hand {
    int tracked;
    int predicted;
    gr_pose grip;
    gr_pose aim;
    float trigger;
    float stick[2]; // right and up, -1 to 1
    float squeeze;
    // held: primary is X or A, secondary is Y or B
    int primary;
    int secondary;
    int stick_click;
} gr_hand;

typedef struct gr_xr_frame {
    int should_render;
    int stage;         // whether poses are in STAGE space, on the floor; else they start at the head
    int64_t time;      // display time in nanoseconds
    int64_t period;    // of the display, in nanoseconds
    gr_view views[2];
    gr_hand hands[2];
    gr_pose head;
} gr_xr_frame;

enum { GR_XR_FAILED, GR_XR_EXIT, GR_XR_IDLE, GR_XR_RUNNING };

// config is the OXRSys settings file; null means OXRSYS_CONFIG_FILE, then the project's, then the app's own
gr_xr* gr_xr_create(int predict_hands, int verbose, const char* config);
void gr_xr_destroy(gr_xr* xr);
gr_context* gr_xr_context(gr_xr* xr);
const char* gr_xr_runtime_name(const gr_xr* xr);
// A copy of the settings file that a patched OXRSys rereads when it is replaced, or null.
const char* gr_xr_live_settings(const gr_xr* xr);
// No effect if the runtime cannot do it; gr_hand's predicted tells.
void gr_xr_set_prediction(gr_xr* xr, int on);

// Vibrates a controller, 0 left and 1 right; does nothing if the runtime cannot.
void gr_xr_haptic(gr_xr* xr, uint32_t hand, float amplitude, float seconds);
// Hands 48 kHz stereo to the runtime, from the audio thread; 1 if a headset plays it.
int gr_xr_audio(void* xr, const float* stereo, uint32_t frames);

int gr_xr_poll(gr_xr* xr);
int gr_xr_request_exit(gr_xr* xr);

// a frame is begin, then acquire and release per eye if it should render, then end
int gr_xr_begin_frame(gr_xr* xr, gr_xr_frame* frame);
gr_target* gr_xr_acquire(gr_xr* xr, uint32_t eye);
int gr_xr_release(gr_xr* xr, uint32_t eye);
int gr_xr_end_frame(gr_xr* xr);

#ifdef __cplusplus
}
#endif
