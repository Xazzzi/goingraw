#pragma once

#define VK_USE_PLATFORM_METAL_EXT
#include <vulkan/vulkan.h>

#import <Metal/Metal.h>

#include <algorithm>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <vector>

#define VK(call)                                                      \
    do                                                                \
    {                                                                 \
        VkResult r_ = (call);                                         \
        if (r_ != VK_SUCCESS)                                         \
        {                                                             \
            printf("FATAL %s = %d (line %d)\n", #call, r_, __LINE__); \
            exit(2);                                                  \
        }                                                             \
    } while (0)

#define REQUIRE(condition)                                       \
    do                                                           \
    {                                                            \
        if (!(condition))                                        \
        {                                                        \
            printf("FATAL %s (line %d)\n", #condition, __LINE__); \
            exit(2);                                             \
        }                                                        \
    } while (0)

constexpr uint32_t kWidth = 2064;
constexpr uint32_t kHeight = 2208;
constexpr VkDeviceSize kLayerBytes = VkDeviceSize(kWidth) * kHeight * 4;

struct Format
{
    const char* name;
    VkFormat vk;
    MTLPixelFormat mtl;
    MTLPixelFormat unorm;
};

constexpr Format kFormats[] = {
    {"BGRA8_UNORM", VK_FORMAT_B8G8R8A8_UNORM, MTLPixelFormatBGRA8Unorm, MTLPixelFormatBGRA8Unorm},
    {"BGRA8_SRGB", VK_FORMAT_B8G8R8A8_SRGB, MTLPixelFormatBGRA8Unorm_sRGB, MTLPixelFormatBGRA8Unorm},
    {"RGBA8_UNORM", VK_FORMAT_R8G8B8A8_UNORM, MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Unorm},
    {"RGBA8_SRGB", VK_FORMAT_R8G8B8A8_SRGB, MTLPixelFormatRGBA8Unorm_sRGB, MTLPixelFormatRGBA8Unorm},
};

inline VkInstance instance;
inline VkPhysicalDevice physical;
inline VkDevice device;
inline VkQueue queue;
inline VkCommandPool pool;
inline VkFence fence;

inline id<MTLDevice> metal;
inline id<MTLCommandQueue> metalQueue;
inline id<MTLComputePipelineState> readPipeline;

inline uint32_t MemoryType(uint32_t bits, VkMemoryPropertyFlags flags)
{
    VkPhysicalDeviceMemoryProperties props;
    vkGetPhysicalDeviceMemoryProperties(physical, &props);
    for (uint32_t i = 0; i < props.memoryTypeCount; ++i)
    {
        if ((bits & (1u << i)) && (props.memoryTypes[i].propertyFlags & flags) == flags)
        {
            return i;
        }
    }
    REQUIRE(!"memory type");
    return 0;
}

inline void Barrier(VkCommandBuffer cmd, VkImage image, uint32_t layers, VkImageLayout from, VkImageLayout to)
{
    VkImageMemoryBarrier b{VK_STRUCTURE_TYPE_IMAGE_MEMORY_BARRIER};
    b.srcAccessMask = VK_ACCESS_MEMORY_WRITE_BIT;
    b.dstAccessMask = VK_ACCESS_MEMORY_READ_BIT | VK_ACCESS_MEMORY_WRITE_BIT;
    b.oldLayout = from;
    b.newLayout = to;
    b.srcQueueFamilyIndex = b.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    b.image = image;
    b.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, 0, layers};
    vkCmdPipelineBarrier(cmd, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, VK_PIPELINE_STAGE_ALL_COMMANDS_BIT, 0, 0,
                         nullptr, 0, nullptr, 1, &b);
}

constexpr uint32_t kTile = 48;

inline uint32_t TileBits(uint32_t tx, uint32_t ty, uint32_t layer, uint32_t seed)
{
    uint32_t h = (tx * 7u + ty * 13u + layer * 3u + seed) * 2654435761u;
    return (h >> 20) & 15u;
}

inline void TilePattern(uint8_t* out, uint32_t layers, uint32_t seed, bool bgra)
{
    for (uint32_t layer = 0; layer < layers; ++layer)
        for (uint32_t y = 0; y < kHeight; ++y)
            for (uint32_t x = 0; x < kWidth; ++x, out += 4)
            {
                const uint32_t bits = TileBits(x / kTile, y / kTile, layer, seed);
                out[bgra ? 2 : 0] = bits & 1 ? 255 : 0;
                out[1] = bits & 2 ? 255 : 0;
                out[bgra ? 0 : 2] = bits & 4 ? 255 : 0;
                out[3] = bits & 8 ? 255 : 0;
            }
}

inline void RenderTiles(VkCommandBuffer cmd, VkImageView view, uint32_t layer, uint32_t seed)
{
    VkRenderingAttachmentInfo color{VK_STRUCTURE_TYPE_RENDERING_ATTACHMENT_INFO};
    color.imageView = view;
    color.imageLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
    color.loadOp = VK_ATTACHMENT_LOAD_OP_CLEAR;
    color.storeOp = VK_ATTACHMENT_STORE_OP_STORE;
    VkRenderingInfo rendering{VK_STRUCTURE_TYPE_RENDERING_INFO};
    rendering.renderArea = {{0, 0}, {kWidth, kHeight}};
    rendering.layerCount = 1;
    rendering.colorAttachmentCount = 1;
    rendering.pColorAttachments = &color;
    vkCmdBeginRendering(cmd, &rendering);
    for (uint32_t bits = 0; bits < 16; ++bits)
    {
        std::vector<VkClearRect> rects;
        for (uint32_t y = 0; y < kHeight; y += kTile)
            for (uint32_t x = 0; x < kWidth; x += kTile)
                if (TileBits(x / kTile, y / kTile, layer, seed) == bits)
                    rects.push_back({{{int32_t(x), int32_t(y)},
                                      {std::min(kTile, kWidth - x), std::min(kTile, kHeight - y)}},
                                     0,
                                     1});
        VkClearAttachment clear{VK_IMAGE_ASPECT_COLOR_BIT, 0, {}};
        clear.clearValue.color = {
            {bits & 1 ? 1.f : 0.f, bits & 2 ? 1.f : 0.f, bits & 4 ? 1.f : 0.f, bits & 8 ? 1.f : 0.f}};
        if (!rects.empty())
            vkCmdClearAttachments(cmd, 1, &clear, uint32_t(rects.size()), rects.data());
    }
    vkCmdEndRendering(cmd);
}

struct Mismatch
{
    uint64_t pixels = 0;
    uint64_t first = 0;
};

inline Mismatch Compare(const uint8_t* got, const uint8_t* want, uint32_t layers)
{
    Mismatch m;
    const uint64_t count = uint64_t(kWidth) * kHeight * layers;
    for (uint64_t p = 0; p < count; ++p)
        if (memcmp(got + p * 4, want + p * 4, 4) != 0 && m.pixels++ == 0)
            m.first = p;
    return m;
}

inline id<MTLBuffer> ReadWithBlit(id<MTLTexture> texture, uint32_t layers)
{
    id<MTLBuffer> out = [metal newBufferWithLength:kLayerBytes * layers options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> cmd = [metalQueue commandBuffer];
    id<MTLBlitCommandEncoder> blit = [cmd blitCommandEncoder];
    for (uint32_t layer = 0; layer < layers; ++layer)
        [blit copyFromTexture:texture
                         sourceSlice:layer
                         sourceLevel:0
                        sourceOrigin:MTLOriginMake(0, 0, 0)
                          sourceSize:MTLSizeMake(kWidth, kHeight, 1)
                            toBuffer:out
                   destinationOffset:kLayerBytes * layer
              destinationBytesPerRow:kWidth * 4
            destinationBytesPerImage:kLayerBytes];
    [blit endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    REQUIRE(cmd.status == MTLCommandBufferStatusCompleted);
    return out;
}

inline id<MTLBuffer> ReadWithShader(id<MTLTexture> texture, const Format& format, uint32_t layers)
{
    id<MTLBuffer> out = [metal newBufferWithLength:kLayerBytes * layers options:MTLResourceStorageModeShared];
    const uint32_t bgra = format.unorm == MTLPixelFormatBGRA8Unorm;
    id<MTLCommandBuffer> cmd = [metalQueue commandBuffer];
    id<MTLComputeCommandEncoder> enc = [cmd computeCommandEncoder];
    [enc setComputePipelineState:readPipeline];
    [enc setBytes:&bgra length:sizeof(bgra) atIndex:1];
    for (uint32_t layer = 0; layer < layers; ++layer)
    {
        id<MTLTexture> view = [texture newTextureViewWithPixelFormat:format.unorm
                                                         textureType:MTLTextureType2D
                                                              levels:NSMakeRange(0, 1)
                                                              slices:NSMakeRange(layer, 1)];
        REQUIRE(view != nil);
        [enc setTexture:view atIndex:0];
        [enc setBuffer:out offset:kLayerBytes * layer atIndex:0];
        [enc dispatchThreads:MTLSizeMake(kWidth, kHeight, 1) threadsPerThreadgroup:MTLSizeMake(16, 16, 1)];
    }
    [enc endEncoding];
    [cmd commit];
    [cmd waitUntilCompleted];
    REQUIRE(cmd.status == MTLCommandBufferStatusCompleted);
    return out;
}

inline void InitMetal()
{
    metal = MTLCreateSystemDefaultDevice();
    metalQueue = [metal newCommandQueue];
    NSError* error = nil;
    id<MTLLibrary> library = [metal newLibraryWithSource:@R"(
        #include <metal_stdlib>
        using namespace metal;
        kernel void readPixels(texture2d<float, access::read> image [[texture(0)]],
                               device uchar4* out [[buffer(0)]],
                               constant uint& bgra [[buffer(1)]],
                               uint2 at [[thread_position_in_grid]])
        {
            const float4 color = image.read(at);
            out[at.y * image.get_width() + at.x] = uchar4(round((bgra ? color.bgra : color) * 255.0));
        })"
                                                  options:nil
                                                    error:&error];
    REQUIRE(library != nil);
    readPipeline = [metal newComputePipelineStateWithFunction:[library newFunctionWithName:@"readPixels"]
                                                        error:&error];
    REQUIRE(readPipeline != nil);
}
