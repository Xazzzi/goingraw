#pragma once
#include "gr.h"

#ifdef __cplusplus
extern "C" {
#endif
gr_window* gr_window_create(const char* title, uint32_t width, uint32_t height);
int gr_window_poll(gr_window* window);
void gr_window_destroy(gr_window* window);
void* gr_window_layer(gr_window* window);
const char* gr_app_resources(void);
#ifdef __cplusplus
}
#endif
