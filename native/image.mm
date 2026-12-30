#include "image.h"

#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>

#include <stdexcept>

std::vector<uint8_t> loadImage(const std::string& path, uint32_t size) {
    NSURL* url = [NSURL fileURLWithPath:@(path.c_str())];
    CGImageSourceRef source = CGImageSourceCreateWithURL((__bridge CFURLRef)url, nullptr);
    CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, nullptr) : nullptr;
    if (source) CFRelease(source);
    if (!image || CGImageGetWidth(image) != size || CGImageGetHeight(image) != size) {
        CGImageRelease(image);
        throw std::runtime_error("cannot read " + path);
    }
    // drawn in its own colour space, so that the values stay as they are
    CGColorSpaceRef space = CGImageGetColorSpace(image);
    const bool gray = CGColorSpaceGetNumberOfComponents(space) == 1;
    std::vector<uint8_t> drawn(size_t(size) * size * (gray ? 1 : 4));
    CGContextRef context = CGBitmapContextCreate(drawn.data(), size, size, 8, size_t(size) * (gray ? 1 : 4), space,
                                                 gray ? uint32_t(kCGImageAlphaNone) : uint32_t(kCGImageAlphaNoneSkipLast));
    if (context) CGContextDrawImage(context, CGRectMake(0, 0, size, size), image);
    CGImageRelease(image);
    if (!context) throw std::runtime_error("cannot draw " + path);
    CGContextRelease(context);
    if (!gray) return drawn;
    std::vector<uint8_t> out(size_t(size) * size * 4);
    for (size_t i = 0; i < drawn.size(); i++)
        for (int c = 0; c < 4; c++) out[i * 4 + c] = drawn[i];
    return out;
}
