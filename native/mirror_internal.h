#pragma once
#include <atomic>
#include <cstddef>

#include "mirror.h"

// vulkan.hpp does not compile with ARC, so mirror.mm has the window and mirror.cpp the copies.
struct MirrorWindow;
struct EyeCopies;

struct gr_mirror {
    std::atomic<bool> wanted{false};
    std::atomic<bool> visible{false};
    // the main thread's
    MirrorWindow* window = nullptr;
    bool stopped = false;
    // the frame loop's
    EyeCopies* copies = nullptr;
};

struct EyePicture {
    const void* pixels; // BGRA, sRGB
    size_t pitch;
    uint32_t width, height;
};

// Shows it from the main thread, and sets done when the pixels are no longer read.
void postPicture(gr_mirror* mirror, EyePicture picture, std::atomic<bool>* done);
void waitForPictures();
