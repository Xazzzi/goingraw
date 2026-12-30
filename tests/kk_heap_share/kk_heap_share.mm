#include "common.h"

constexpr auto kHeapHandle = VK_EXTERNAL_MEMORY_HANDLE_TYPE_MTLHEAP_BIT_EXT;

enum class Fill
{
    Upload,
    CopyOfUpload,
    CopyOfRendered,
};

const char* Name(Fill fill)
{
    switch (fill)
    {
    case Fill::Upload: return "upload";
    case Fill::CopyOfUpload: return "copy-of-upload";
    case Fill::CopyOfRendered: return "copy-of-rendered";
    }
}

PFN_vkGetMemoryMetalHandleEXT getMemoryMetalHandle;

struct Buffer
{
    VkBuffer buffer;
    VkDeviceMemory memory;
    uint8_t* map;
};

Buffer MakeBuffer(VkDeviceSize size)
{
    Buffer b{};
    VkBufferCreateInfo info{VK_STRUCTURE_TYPE_BUFFER_CREATE_INFO};
    info.size = size;
    info.usage = VK_BUFFER_USAGE_TRANSFER_SRC_BIT;
    VK(vkCreateBuffer(device, &info, nullptr, &b.buffer));
    VkMemoryRequirements reqs;
    vkGetBufferMemoryRequirements(device, b.buffer, &reqs);
    VkMemoryAllocateInfo alloc{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    alloc.allocationSize = reqs.size;
    alloc.memoryTypeIndex = MemoryType(reqs.memoryTypeBits, VK_MEMORY_PROPERTY_HOST_VISIBLE_BIT |
                                                                VK_MEMORY_PROPERTY_HOST_COHERENT_BIT);
    VK(vkAllocateMemory(device, &alloc, nullptr, &b.memory));
    VK(vkBindBufferMemory(device, b.buffer, b.memory, 0));
    VK(vkMapMemory(device, b.memory, 0, VK_WHOLE_SIZE, 0, reinterpret_cast<void**>(&b.map)));
    return b;
}

struct Image
{
    VkImage image;
    VkDeviceMemory memory;
    VkMemoryRequirements reqs;
    VkDeviceSize offset;
};

Image MakeImage(VkFormat format, uint32_t layers, VkImageUsageFlags usage, bool exportable, bool useOffset)
{
    Image i{};
    VkExternalMemoryImageCreateInfo external{VK_STRUCTURE_TYPE_EXTERNAL_MEMORY_IMAGE_CREATE_INFO};
    external.handleTypes = kHeapHandle;
    VkImageCreateInfo info{VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO};
    info.pNext = exportable ? &external : nullptr;
    info.imageType = VK_IMAGE_TYPE_2D;
    info.format = format;
    info.extent = {kWidth, kHeight, 1};
    info.mipLevels = 1;
    info.arrayLayers = layers;
    info.samples = VK_SAMPLE_COUNT_1_BIT;
    info.tiling = VK_IMAGE_TILING_OPTIMAL;
    info.usage = usage;
    VK(vkCreateImage(device, &info, nullptr, &i.image));
    vkGetImageMemoryRequirements(device, i.image, &i.reqs);
    i.offset = useOffset ? i.reqs.alignment * 3 : 0;

    VkExportMemoryAllocateInfo exportInfo{VK_STRUCTURE_TYPE_EXPORT_MEMORY_ALLOCATE_INFO};
    exportInfo.handleTypes = kHeapHandle;
    VkMemoryAllocateInfo alloc{VK_STRUCTURE_TYPE_MEMORY_ALLOCATE_INFO};
    alloc.pNext = exportable ? &exportInfo : nullptr;
    alloc.allocationSize = i.offset + i.reqs.size;
    alloc.memoryTypeIndex = MemoryType(i.reqs.memoryTypeBits, VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    VK(vkAllocateMemory(device, &alloc, nullptr, &i.memory));
    VK(vkBindImageMemory(device, i.image, i.memory, i.offset));
    return i;
}

void Destroy(const Image& i)
{
    vkDestroyImage(device, i.image, nullptr);
    vkFreeMemory(device, i.memory, nullptr);
}

void NoisePattern(uint8_t* out, uint32_t layers, uint32_t seed)
{
    auto* pixels = reinterpret_cast<uint32_t*>(out);
    for (uint32_t layer = 0; layer < layers; ++layer)
        for (uint32_t y = 0; y < kHeight; ++y)
            for (uint32_t x = 0; x < kWidth; ++x)
            {
                const bool smooth = ((x / 64) + (y / 64)) % 2;
                uint32_t h = (x * 73856093u) ^ (y * 19349663u) ^ ((layer + 1) * 83492791u) ^ seed;
                h = (h ^ (h >> 13)) * 1274126177u;
                *pixels++ = smooth ? ((x / 8 + seed) & 255) | ((y / 8) & 255) << 8 | (layer * 90) << 16 | 0xff000000u
                                   : h ^ (h >> 16);
            }
}

std::vector<uint8_t> ReadWithCpu(id<MTLTexture> texture, uint32_t layers)
{
    std::vector<uint8_t> out(kLayerBytes * layers);
    for (uint32_t layer = 0; layer < layers; ++layer)
        [texture getBytes:out.data() + kLayerBytes * layer
              bytesPerRow:kWidth * 4
            bytesPerImage:kLayerBytes
               fromRegion:MTLRegionMake2D(0, 0, kWidth, kHeight)
              mipmapLevel:0
                    slice:layer];
    return out;
}

MTLTextureDescriptor* DescriptorFor(const Format& format, uint32_t layers, id<MTLHeap> heap)
{
    MTLTextureDescriptor* d = [MTLTextureDescriptor new];
    d.textureType = layers > 1 ? MTLTextureType2DArray : MTLTextureType2D;
    d.pixelFormat = format.mtl;
    d.width = kWidth;
    d.height = kHeight;
    d.arrayLength = layers;
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageRenderTarget;
    d.resourceOptions = heap.resourceOptions;
    return d;
}

bool Report(const char* method, const Mismatch& m)
{
    if (m.pixels == 0)
        return true;
    printf("    %s: %llu wrong pixels, first at layer %llu x %llu y %llu\n", method, m.pixels,
           m.first / (uint64_t(kWidth) * kHeight), m.first % kWidth, m.first / kWidth % kHeight);
    return false;
}

bool RunCase(const Format& format, uint32_t layers, bool useOffset, Fill fill)
{
    const bool bgra = format.unorm == MTLPixelFormatBGRA8Unorm;
    Image shared = MakeImage(format.vk, layers, VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT, true,
                             useOffset);
    Image source = MakeImage(format.vk, layers,
                             VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT | VK_IMAGE_USAGE_TRANSFER_SRC_BIT |
                                 VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT,
                             false, false);
    Buffer staging = MakeBuffer(kLayerBytes * layers);

    VkMemoryGetMetalHandleInfoEXT handleInfo{VK_STRUCTURE_TYPE_MEMORY_GET_METAL_HANDLE_INFO_EXT};
    handleInfo.memory = shared.memory;
    handleInfo.handleType = kHeapHandle;
    void* handle = nullptr;
    VK(getMemoryMetalHandle(device, &handleInfo, &handle));
    id<MTLHeap> heap = (__bridge id<MTLHeap>)handle;
    REQUIRE(heap.type == MTLHeapTypePlacement);
    REQUIRE(heap.device == metal);

    MTLTextureDescriptor* descriptor = DescriptorFor(format, layers, heap);
    const MTLSizeAndAlign layout = [metal heapTextureSizeAndAlignWithDescriptor:descriptor];
    bool ok = layout.size == shared.reqs.size && layout.align == shared.reqs.alignment;
    if (!ok)
        printf("    layout: metal %lu/%lu, vulkan %llu/%llu\n", layout.size, layout.align, shared.reqs.size,
               shared.reqs.alignment);
    id<MTLTexture> texture = [heap newTextureWithDescriptor:descriptor offset:shared.offset];
    REQUIRE(texture != nil);

    std::vector<VkImageView> views(layers);
    for (uint32_t layer = 0; layer < layers; ++layer)
    {
        VkImageViewCreateInfo info{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
        info.image = source.image;
        info.viewType = VK_IMAGE_VIEW_TYPE_2D;
        info.format = format.vk;
        info.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, layer, 1};
        VK(vkCreateImageView(device, &info, nullptr, &views[layer]));
    }

    std::vector<uint8_t> want(kLayerBytes * layers);
    for (uint32_t round = 0; round < 3; ++round)
    {
        const uint32_t seed = 17 + round * 101;
        if (fill == Fill::CopyOfRendered)
            TilePattern(want.data(), layers, seed, bgra);
        else
            NoisePattern(want.data(), layers, seed);
        memcpy(staging.map, want.data(), want.size());

        VkCommandBufferAllocateInfo alloc{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
        alloc.commandPool = pool;
        alloc.commandBufferCount = 1;
        VkCommandBuffer cmd;
        VK(vkAllocateCommandBuffers(device, &alloc, &cmd));
        VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
        begin.flags = VK_COMMAND_BUFFER_USAGE_ONE_TIME_SUBMIT_BIT;
        VK(vkBeginCommandBuffer(cmd, &begin));

        VkBufferImageCopy upload{};
        upload.imageSubresource = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 0, layers};
        upload.imageExtent = {kWidth, kHeight, 1};
        Barrier(cmd, shared.image, layers, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL);
        if (fill == Fill::Upload)
        {
            vkCmdCopyBufferToImage(cmd, staging.buffer, shared.image, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1,
                                   &upload);
        }
        else
        {
            VkImageLayout sourceLayout = VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL;
            if (fill == Fill::CopyOfRendered)
                sourceLayout = VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL;
            Barrier(cmd, source.image, layers, VK_IMAGE_LAYOUT_UNDEFINED, sourceLayout);
            if (fill == Fill::CopyOfRendered)
                for (uint32_t layer = 0; layer < layers; ++layer)
                    RenderTiles(cmd, views[layer], layer, seed);
            else
                vkCmdCopyBufferToImage(cmd, staging.buffer, source.image, sourceLayout, 1, &upload);
            Barrier(cmd, source.image, layers, sourceLayout, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL);
            VkImageCopy copy{};
            copy.srcSubresource = copy.dstSubresource = upload.imageSubresource;
            copy.extent = upload.imageExtent;
            vkCmdCopyImage(cmd, source.image, VK_IMAGE_LAYOUT_TRANSFER_SRC_OPTIMAL, shared.image,
                           VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, 1, &copy);
        }
        Barrier(cmd, shared.image, layers, VK_IMAGE_LAYOUT_TRANSFER_DST_OPTIMAL, VK_IMAGE_LAYOUT_GENERAL);
        VK(vkEndCommandBuffer(cmd));
        VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
        submit.commandBufferCount = 1;
        submit.pCommandBuffers = &cmd;
        VK(vkQueueSubmit(queue, 1, &submit, fence));
        VK(vkWaitForFences(device, 1, &fence, VK_TRUE, 10'000'000'000ull));
        VK(vkResetFences(device, 1, &fence));
        vkFreeCommandBuffers(device, pool, 1, &cmd);

        ok &= Report("shader", Compare(static_cast<uint8_t*>(ReadWithShader(texture, format, layers).contents),
                                       want.data(), layers));
        ok &= Report("blit", Compare(static_cast<uint8_t*>(ReadWithBlit(texture, layers).contents), want.data(),
                                     layers));
        ok &= Report("cpu", Compare(ReadWithCpu(texture, layers).data(), want.data(), layers));
        want[kLayerBytes / 2] ^= 1;
        REQUIRE(Compare(static_cast<uint8_t*>(ReadWithBlit(texture, layers).contents), want.data(), layers).pixels != 0);
    }

    printf("%s %-11s layers=%u offset=%-6llu %-16s heap=%lu optimized=%d\n", ok ? "PASS" : "FAIL", format.name,
           layers, shared.offset, Name(fill), heap.size, texture.allowGPUOptimizedContents);

    for (VkImageView view : views)
        vkDestroyImageView(device, view, nullptr);
    Destroy(source);
    Destroy(shared);
    vkDestroyBuffer(device, staging.buffer, nullptr);
    vkFreeMemory(device, staging.memory, nullptr);
    return ok;
}

void InitVulkan()
{
    VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO};
    app.apiVersion = VK_API_VERSION_1_3;
    VkInstanceCreateInfo info{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    info.pApplicationInfo = &app;
    VK(vkCreateInstance(&info, nullptr, &instance));
    uint32_t count = 1;
    vkEnumeratePhysicalDevices(instance, &count, &physical);
    REQUIRE(count == 1);

    VkPhysicalDeviceDriverProperties driver{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES};
    VkPhysicalDeviceProperties2 props{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, &driver, {}};
    vkGetPhysicalDeviceProperties2(physical, &props);
    printf("device: %s, driver: %s %s\n", props.properties.deviceName, driver.driverName, driver.driverInfo);

    for (const Format& format : kFormats)
    {
        VkPhysicalDeviceExternalImageFormatInfo external{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_EXTERNAL_IMAGE_FORMAT_INFO};
        external.handleType = kHeapHandle;
        VkPhysicalDeviceImageFormatInfo2 query{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_IMAGE_FORMAT_INFO_2};
        query.pNext = &external;
        query.format = format.vk;
        query.type = VK_IMAGE_TYPE_2D;
        query.tiling = VK_IMAGE_TILING_OPTIMAL;
        query.usage = VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT;
        VkExternalImageFormatProperties externalProps{VK_STRUCTURE_TYPE_EXTERNAL_IMAGE_FORMAT_PROPERTIES};
        VkImageFormatProperties2 result{VK_STRUCTURE_TYPE_IMAGE_FORMAT_PROPERTIES_2, &externalProps, {}};
        VK(vkGetPhysicalDeviceImageFormatProperties2(physical, &query, &result));
        const auto features = externalProps.externalMemoryProperties.externalMemoryFeatures;
        REQUIRE(features & VK_EXTERNAL_MEMORY_FEATURE_EXPORTABLE_BIT);
        REQUIRE(!(features & VK_EXTERNAL_MEMORY_FEATURE_DEDICATED_ONLY_BIT));
    }

    const float priority = 1;
    VkDeviceQueueCreateInfo queueInfo{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
    queueInfo.queueCount = 1;
    queueInfo.pQueuePriorities = &priority;
    const char* extension = VK_EXT_EXTERNAL_MEMORY_METAL_EXTENSION_NAME;
    VkPhysicalDeviceVulkan13Features features{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
    features.dynamicRendering = VK_TRUE;
    VkDeviceCreateInfo deviceInfo{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
    deviceInfo.pNext = &features;
    deviceInfo.queueCreateInfoCount = 1;
    deviceInfo.pQueueCreateInfos = &queueInfo;
    deviceInfo.enabledExtensionCount = 1;
    deviceInfo.ppEnabledExtensionNames = &extension;
    VK(vkCreateDevice(physical, &deviceInfo, nullptr, &device));
    vkGetDeviceQueue(device, 0, 0, &queue);
    getMemoryMetalHandle = reinterpret_cast<PFN_vkGetMemoryMetalHandleEXT>(
        vkGetDeviceProcAddr(device, "vkGetMemoryMetalHandleEXT"));
    REQUIRE(getMemoryMetalHandle != nullptr);
    printf("vkExportMetalObjectsEXT: %s\n",
           vkGetDeviceProcAddr(device, "vkExportMetalObjectsEXT") ? "present" : "absent");

    VkCommandPoolCreateInfo poolInfo{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
    VK(vkCreateCommandPool(device, &poolInfo, nullptr, &pool));
    VkFenceCreateInfo fenceInfo{VK_STRUCTURE_TYPE_FENCE_CREATE_INFO};
    VK(vkCreateFence(device, &fenceInfo, nullptr, &fence));
}

int main()
{
    setvbuf(stdout, nullptr, _IONBF, 0);
    uint32_t failures = 0, cases = 0;
    @autoreleasepool
    {
        InitMetal();
        InitVulkan();
    }
    for (const Format& format : kFormats)
        for (uint32_t layers : {1u, 2u})
            for (bool useOffset : {false, true})
                for (Fill fill : {Fill::Upload, Fill::CopyOfUpload, Fill::CopyOfRendered})
                    @autoreleasepool
                    {
                        ++cases;
                        failures += !RunCase(format, layers, useOffset, fill);
                    }
    printf("%u cases, %u failed\n", cases, failures);
    return failures ? 1 : 0;
}
