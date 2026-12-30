#include "font.h"
#include "gr.h"

#import <Cocoa/Cocoa.h>
#import <CoreText/CoreText.h>

#include <algorithm>
#include <cmath>

namespace {

constexpr int oversample = 4, hires = FontAtlas::cell * oversample;
constexpr float em = 40, pen = 10, baseline = 46, spread = 6;
constexpr uint32_t characters = 95, firstIcon = 12 * FontAtlas::columns;

CTFontRef makeFont(int weight, CGFloat size) {
    return CTFontCreateWithName(weight ? CFSTR("AvenirNext-Heavy") : CFSTR("AvenirNext-Bold"), size, nullptr);
}

// Squared distance to the nearest zero of `f`, along one line (Felzenszwalb and Huttenlocher).
void line(float* f, int n, int stride) {
    std::vector<float> g(n), z(n + 1);
    std::vector<int> v(n);
    for (int i = 0; i < n; i++) g[i] = f[i * stride];
    int k = 0;
    v[0] = 0;
    z[0] = -1e20f;
    z[1] = 1e20f;
    for (int q = 1; q < n; q++) {
        float s;
        while (true) {
            s = ((g[q] + float(q) * q) - (g[v[k]] + float(v[k]) * v[k])) / (2.0f * (q - v[k]));
            if (s > z[k]) break;
            k--;
        }
        v[++k] = q;
        z[k] = s;
        z[k + 1] = 1e20f;
    }
    k = 0;
    for (int q = 0; q < n; q++) {
        while (z[k + 1] < q) k++;
        f[q * stride] = float(q - v[k]) * (q - v[k]) + g[v[k]];
    }
}

std::vector<float> distances(const std::vector<uint8_t>& mask, bool to_ink) {
    std::vector<float> f(hires * hires);
    for (int i = 0; i < hires * hires; i++) f[i] = (mask[i] >= 128) == to_ink ? 0.0f : 1e10f;
    for (int x = 0; x < hires; x++) line(&f[x], hires, hires);
    for (int y = 0; y < hires; y++) line(&f[y * hires], hires, 1);
    return f;
}

void field(const std::vector<uint8_t>& mask, std::vector<uint8_t>& atlas, uint32_t cell) {
    const std::vector<float> outside = distances(mask, true), inside = distances(mask, false);
    const uint32_t left = cell % FontAtlas::columns * FontAtlas::cell, top = cell / FontAtlas::columns * FontAtlas::cell;
    for (int y = 0; y < int(FontAtlas::cell); y++)
        for (int x = 0; x < int(FontAtlas::cell); x++) {
            const int at = (y * oversample + oversample / 2) * hires + x * oversample + oversample / 2;
            const float d = mask[at] >= 128 ? std::sqrt(inside[at]) : -std::sqrt(outside[at]);
            const float value = std::clamp(0.5f + d / (2 * spread * oversample), 0.0f, 1.0f);
            atlas[size_t(top + y) * FontAtlas::width + left + x] = uint8_t(value * 255 + 0.5f);
        }
}

// Icons are drawn in a square of 48 units, x right and y up.
void icon(CGContextRef c, int which) {
    auto move = [&](CGFloat x, CGFloat y) { CGContextMoveToPoint(c, x, y); };
    auto to = [&](CGFloat x, CGFloat y) { CGContextAddLineToPoint(c, x, y); };
    auto stroke = [&](CGFloat width) {
        CGContextSetLineWidth(c, width);
        CGContextStrokePath(c);
    };
    auto rect = [&](CGFloat x, CGFloat y, CGFloat w, CGFloat h, CGFloat r) {
        CGPathRef path = CGPathCreateWithRoundedRect(CGRectMake(x, y, w, h), r, r, nullptr);
        CGContextAddPath(c, path);
        CGPathRelease(path);
    };
    auto fill = [&] { CGContextFillPath(c); };
    auto circle = [&](CGFloat x, CGFloat y, CGFloat r) { CGContextAddEllipseInRect(c, CGRectMake(x - r, y - r, 2 * r, 2 * r)); };
    auto handle = [&] {
        move(14, 20);
        to(8, 4);
        stroke(9);
    };
    switch (which) {
        case 0: // hand
            for (int i = 0; i < 4; i++) rect(13 + 6.5 * i, 22, 5, i == 0 || i == 3 ? 18 : 22, 2.5);
            rect(13, 6, 24.5, 22, 8);
            fill();
            move(14, 16);
            to(6, 25);
            stroke(6);
            break;
        case 1: // cable
            circle(24, 26, 15);
            stroke(5);
            circle(24, 26, 7);
            stroke(4);
            move(33, 14);
            CGContextAddCurveToPoint(c, 40, 6, 30, 2, 44, 3);
            stroke(5);
            break;
        case 2: // spray can
            rect(10, 3, 18, 30, 5);
            rect(13, 34, 12, 5, 1);
            rect(16, 40, 7, 6, 1);
            fill();
            for (int i = 0; i < 3; i++) circle(33 + 5 * i, 43 - 5 * i, 2.2), circle(34 + 5 * i, 43, 2.2);
            fill();
            break;
        case 3: // decals: a star
            for (int i = 0; i < 10; i++) {
                const CGFloat a = M_PI / 2 + i * M_PI / 5, r = i % 2 ? 9 : 21;
                if (i == 0) move(24 + r * cos(a), 23 + r * sin(a));
                else to(24 + r * cos(a), 23 + r * sin(a));
            }
            CGContextClosePath(c);
            fill();
            break;
        case 4: // trowel
            move(28, 45);
            to(45, 28);
            to(17, 17);
            CGContextClosePath(c);
            fill();
            move(24, 24);
            to(16, 16);
            stroke(4);
            move(17, 17);
            to(5, 5);
            stroke(9);
            break;
        case 5: // drill
            rect(6, 24, 26, 16, 5);
            fill();
            rect(32, 28, 6, 8, 1);
            fill();
            move(38, 32);
            to(47, 32);
            stroke(4);
            move(18, 27);
            to(13, 8);
            stroke(9);
            rect(5, 2, 17, 8, 3);
            fill();
            break;
        case 6: // fabricator: a cube being made
            move(22, 40);
            to(38, 31);
            to(38, 13);
            to(22, 4);
            to(6, 13);
            to(6, 31);
            CGContextClosePath(c);
            move(6, 31);
            to(22, 22);
            to(38, 31);
            move(22, 22);
            to(22, 4);
            stroke(4);
            move(40, 46);
            to(40, 34);
            move(34, 40);
            to(46, 40);
            stroke(4);
            break;
        case 7: // welder: a torch and its spark
            move(5, 7);
            to(24, 26);
            stroke(10);
            move(24, 26);
            to(30, 32);
            stroke(5);
            for (int i = 0; i < 8; i++) {
                const CGFloat a = i * M_PI / 4, r = i % 2 ? 8 : 12;
                move(35 + 4 * cos(a), 37 + 4 * sin(a));
                to(35 + r * cos(a), 37 + r * sin(a));
            }
            stroke(3);
            break;
        case 8: // saw
            for (int i = 0; i < 24; i++) {
                const CGFloat a = i * M_PI / 12, r = i % 2 ? 16 : 22;
                if (i == 0) move(24 + r * cos(a), 24 + r * sin(a));
                else to(24 + r * cos(a), 24 + r * sin(a));
            }
            CGContextClosePath(c);
            circle(24, 24, 5);
            CGContextEOFillPath(c);
            break;
        case 9: // wrench
            move(8, 8);
            to(30, 30);
            stroke(9);
            CGContextAddArc(c, 33, 33, 10, M_PI * 0.42, M_PI * 0.08, 0);
            stroke(7);
            break;
        case 10: // nailgun
            rect(8, 27, 30, 15, 4);
            fill();
            rect(36, 30, 9, 9, 1);
            fill();
            move(16, 29);
            to(11, 6);
            stroke(8);
            move(40, 30);
            to(34, 8);
            to(20, 8);
            stroke(5);
            break;
        case 11: // crowbar
            move(5, 8);
            to(10, 7);
            to(33, 34);
            CGContextAddCurveToPoint(c, 39, 42, 45, 40, 43, 30);
            stroke(6);
            break;
        case 12: // close
            move(12, 12);
            to(36, 36);
            move(12, 36);
            to(36, 12);
            stroke(6);
            break;
        case 13: // left
            move(30, 10);
            to(16, 24);
            to(30, 38);
            stroke(6);
            break;
        case 14: // right
            move(18, 10);
            to(32, 24);
            to(18, 38);
            stroke(6);
            break;
        case 15: // coin
            circle(24, 24, 20);
            stroke(4);
            move(30, 31);
            CGContextAddCurveToPoint(c, 22, 37, 13, 27, 24, 24);
            CGContextAddCurveToPoint(c, 35, 21, 26, 11, 18, 17);
            move(24, 38);
            to(24, 10);
            stroke(3.5);
            break;
        case 16: // cube
            move(24, 45);
            to(43, 34);
            to(43, 13);
            to(24, 3);
            to(5, 13);
            to(5, 34);
            CGContextClosePath(c);
            move(5, 34);
            to(24, 24);
            to(43, 34);
            move(24, 24);
            to(24, 3);
            stroke(4);
            break;
        case 17: // check
            move(9, 24);
            to(20, 13);
            to(39, 35);
            stroke(7);
            break;
        case 18: // pencil
            move(13, 13);
            to(38, 38);
            stroke(10);
            move(5, 5);
            to(8, 16);
            to(16, 8);
            CGContextClosePath(c);
            CGContextFillPath(c);
            break;
        case 19: // tape measure: its case and the blade drawn out
            rect(5, 14, 28, 28, 9);
            circle(19, 28, 5);
            CGContextEOFillPath(c);
            rect(19, 6, 26, 7, 1);
            rect(40, 4, 5, 13, 1);
            CGContextFillPath(c);
            break;
        case 20: // angle tool
            move(40, 40);
            to(7, 9);
            to(44, 9);
            stroke(7);
            CGContextAddArc(c, 7, 9, 21, 0, M_PI * 0.24, 0);
            stroke(3.5);
            break;
        case 21: // scanner: its screen above a grip
            rect(7, 21, 34, 24, 5);
            rect(13, 27, 22, 12, 2);
            CGContextEOFillPath(c);
            move(21, 21);
            to(17, 5);
            stroke(10);
            break;
        case 22: // impact gun
            rect(12, 26, 22, 17, 5);
            rect(33, 28, 6, 13, 2);
            rect(39, 31, 7, 7, 1);
            fill();
            move(21, 29);
            to(16, 9);
            stroke(9);
            rect(7, 2, 18, 9, 2);
            fill();
            break;
        case 23: // hammer
            rect(8, 32, 32, 11, 3);
            fill();
            move(24, 32);
            to(24, 5);
            stroke(7);
            break;
    }
}
constexpr uint32_t icons = 24;
static_assert(firstIcon + icons <= FontAtlas::columns * FontAtlas::rows);

} // namespace

void gr_font_advances(float* out) {
    for (int weight = 0; weight < 2; weight++) {
        CTFontRef font = makeFont(weight, 1000);
        for (uint32_t i = 0; i < characters; i++) {
            const UniChar character = UniChar(' ' + i);
            CGGlyph glyph = 0;
            CTFontGetGlyphsForCharacters(font, &character, &glyph, 1);
            out[weight * characters + i] = float(CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal, &glyph, nullptr, 1) / 1000);
        }
        CFRelease(font);
    }
}

FontAtlas rasterizeFont() {
    FontAtlas atlas;
    std::vector<uint8_t> pixels(FontAtlas::width * FontAtlas::height);
    std::vector<uint8_t> mask(hires * hires);
    CGColorSpaceRef gray = CGColorSpaceCreateDeviceGray();
    CGContextRef context = CGBitmapContextCreate(mask.data(), hires, hires, 8, hires, gray, kCGImageAlphaNone);
    CGContextSetGrayFillColor(context, 1, 1);
    CGContextSetGrayStrokeColor(context, 1, 1);
    CGContextSetLineCap(context, kCGLineCapRound);
    CGContextSetLineJoin(context, kCGLineJoinRound);

    for (int weight = 0; weight < 2; weight++) {
        CTFontRef font = makeFont(weight, em * oversample);
        for (uint32_t i = 0; i < characters; i++) {
            const UniChar character = UniChar(' ' + i);
            CGGlyph glyph;
            if (!CTFontGetGlyphsForCharacters(font, &character, &glyph, 1)) continue;
            std::fill(mask.begin(), mask.end(), 0);
            const CGPoint origin = {pen * oversample, (FontAtlas::cell - baseline) * oversample};
            CTFontDrawGlyphs(font, &glyph, &origin, 1, context);
            field(mask, pixels, weight * characters + i);
        }
        CFRelease(font);
    }
    for (uint32_t i = 0; i < icons; i++) {
        std::fill(mask.begin(), mask.end(), 0);
        CGContextSaveGState(context);
        CGContextScaleCTM(context, oversample, oversample);
        CGContextTranslateCTM(context, (FontAtlas::cell - 48) / 2.0, (FontAtlas::cell - 48) / 2.0);
        icon(context, int(i));
        CGContextRestoreGState(context);
        field(mask, pixels, firstIcon + i);
    }
    CGContextRelease(context);
    CGColorSpaceRelease(gray);

    // Cells halve evenly at each of these levels, so neighbours do not run into each other.
    atlas.levels.push_back(std::move(pixels));
    for (uint32_t w = FontAtlas::width / 2, h = FontAtlas::height / 2; w >= FontAtlas::columns * 16; w /= 2, h /= 2) {
        const std::vector<uint8_t>& from = atlas.levels.back();
        std::vector<uint8_t> level(w * h);
        for (uint32_t y = 0; y < h; y++)
            for (uint32_t x = 0; x < w; x++) {
                const uint8_t* top = &from[size_t(2 * y) * 2 * w + 2 * x];
                level[size_t(y) * w + x] = uint8_t((top[0] + top[1] + top[2 * w] + top[2 * w + 1] + 2) / 4);
            }
        atlas.levels.push_back(std::move(level));
    }
    return atlas;
}
