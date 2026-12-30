// Links OXRSys's own swapchain code and compares every pixel its streaming snapshots show Metal.
#include "common.h"

#include "OpenXRPlatform.h"
#include "Swapchain.h"
#include "VulkanDispatch.h"

#include <cstring>
#include <map>
#include <string>

VulkanDispatch gVulkanDispatch;

namespace
{
std::map<std::string, int> calls;
PFN_vkGetDeviceProcAddr realGetDeviceProcAddr;
PFN_vkExportMetalObjectsEXT realExport;
PFN_vkGetMemoryMetalHandleEXT realGetHandle;

VKAPI_ATTR void VKAPI_CALL CountedExport(VkDevice d, VkExportMetalObjectsInfoEXT* info)
{
    ++calls["vkExportMetalObjectsEXT"];
    realExport(d, info);
}

VKAPI_ATTR VkResult VKAPI_CALL CountedGetHandle(VkDevice d, const VkMemoryGetMetalHandleInfoEXT* info, void** handle)
{
    ++calls["vkGetMemoryMetalHandleEXT"];
    return realGetHandle(d, info, handle);
}

VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL CountingGetDeviceProcAddr(VkDevice d, const char* name)
{
    PFN_vkVoidFunction function = realGetDeviceProcAddr(d, name);
    if (function && !strcmp(name, "vkExportMetalObjectsEXT"))
    {
        realExport = reinterpret_cast<PFN_vkExportMetalObjectsEXT>(function);
        return reinterpret_cast<PFN_vkVoidFunction>(CountedExport);
    }
    if (function && !strcmp(name, "vkGetMemoryMetalHandleEXT"))
    {
        realGetHandle = reinterpret_cast<PFN_vkGetMemoryMetalHandleEXT>(function);
        return reinterpret_cast<PFN_vkVoidFunction>(CountedGetHandle);
    }
    return function;
}

void InitDevice()
{
    VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO};
    app.apiVersion = VK_API_VERSION_1_3;
    const char* portability = VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME;
    VkInstanceCreateInfo info{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    info.flags = VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR;
    info.pApplicationInfo = &app;
    info.enabledExtensionCount = 1;
    info.ppEnabledExtensionNames = &portability;
    VK(vkCreateInstance(&info, nullptr, &instance));
    uint32_t count = 1;
    vkEnumeratePhysicalDevices(instance, &count, &physical);
    REQUIRE(count == 1);
    gVulkanDispatch.getInstanceProcAddr = vkGetInstanceProcAddr;
    gVulkanDispatch.LoadInstanceFunctions(instance);
    realGetDeviceProcAddr = gVulkanDispatch.getDeviceProcAddr;
    gVulkanDispatch.getDeviceProcAddr = CountingGetDeviceProcAddr;

    VkPhysicalDeviceDriverProperties driver{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_DRIVER_PROPERTIES};
    VkPhysicalDeviceProperties2 props{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_PROPERTIES_2, &driver, {}};
    vkGetPhysicalDeviceProperties2(physical, &props);
    printf("driver: %s %s\n", driver.driverName, driver.driverInfo);

    const std::vector<std::string> required = RequiredVulkanDeviceExtensions(gVulkanDispatch, physical);
    std::vector<const char*> names;
    for (const std::string& name : required)
    {
        printf("required device extension: %s\n", name.c_str());
        names.push_back(name.c_str());
    }
    const float priority = 1;
    VkDeviceQueueCreateInfo queueInfo{VK_STRUCTURE_TYPE_DEVICE_QUEUE_CREATE_INFO};
    queueInfo.queueCount = 1;
    queueInfo.pQueuePriorities = &priority;
    VkPhysicalDeviceVulkan13Features features{VK_STRUCTURE_TYPE_PHYSICAL_DEVICE_VULKAN_1_3_FEATURES};
    features.dynamicRendering = VK_TRUE;
    VkDeviceCreateInfo deviceInfo{VK_STRUCTURE_TYPE_DEVICE_CREATE_INFO};
    deviceInfo.pNext = &features;
    deviceInfo.queueCreateInfoCount = 1;
    deviceInfo.pQueueCreateInfos = &queueInfo;
    deviceInfo.enabledExtensionCount = uint32_t(names.size());
    deviceInfo.ppEnabledExtensionNames = names.data();
    VK(vkCreateDevice(physical, &deviceInfo, nullptr, &device));
    vkGetDeviceQueue(device, 0, 0, &queue);
    VkCommandPoolCreateInfo poolInfo{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
    VK(vkCreateCommandPool(device, &poolInfo, nullptr, &pool));
}

bool RunCase(const Format& format, uint32_t layers)
{
    VulkanGraphicsContext context;
    context.instance = instance;
    context.physicalDevice = physical;
    context.device = device;
    context.queue = queue;
    XrSwapchainCreateInfo info{XR_TYPE_SWAPCHAIN_CREATE_INFO};
    info.usageFlags = XR_SWAPCHAIN_USAGE_COLOR_ATTACHMENT_BIT;
    info.format = format.vk;
    info.sampleCount = info.faceCount = info.mipCount = 1;
    info.width = kWidth;
    info.height = kHeight;
    info.arraySize = layers;

    calls.clear();
    bool ok = true;
    uint32_t checked = 0;
    {
        Swapchain swapchain(GraphicsContext::Vulkan(context, (__bridge void*)metal), &info);
        REQUIRE(swapchain.InitializationResult() == XR_SUCCESS);
        swapchain.SetStreamingSnapshotDemand(std::make_shared<std::atomic_bool>(true));
        XrSwapchainImageVulkanKHR images[3];
        uint32_t count = 0;
        REQUIRE(swapchain.EnumerateImages(3, &count, reinterpret_cast<XrSwapchainImageBaseHeader*>(images)) ==
                XR_SUCCESS);

        std::vector<uint8_t> want(kLayerBytes * layers);
        std::vector<VkImageView> views;
        for (uint32_t frame = 0; frame < 8; ++frame)
        {
            uint32_t index = 0;
            XrSwapchainImageWaitInfo wait{XR_TYPE_SWAPCHAIN_IMAGE_WAIT_INFO};
            REQUIRE(swapchain.AcquireImage(nullptr, &index) == XR_SUCCESS);
            REQUIRE(swapchain.WaitImage(&wait) == XR_SUCCESS);

            VkCommandBufferAllocateInfo alloc{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
            alloc.commandPool = pool;
            alloc.commandBufferCount = 1;
            VkCommandBuffer cmd;
            VK(vkAllocateCommandBuffers(device, &alloc, &cmd));
            VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
            VK(vkBeginCommandBuffer(cmd, &begin));
            Barrier(cmd, images[index].image, layers, VK_IMAGE_LAYOUT_UNDEFINED,
                    VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
            for (uint32_t layer = 0; layer < layers; ++layer)
            {
                VkImageViewCreateInfo view{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
                view.image = images[index].image;
                view.viewType = VK_IMAGE_VIEW_TYPE_2D;
                view.format = format.vk;
                view.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, layer, 1};
                views.push_back(VK_NULL_HANDLE);
                VK(vkCreateImageView(device, &view, nullptr, &views.back()));
                RenderTiles(cmd, views.back(), layer, frame * 37);
            }
            VK(vkEndCommandBuffer(cmd));
            VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
            submit.commandBufferCount = 1;
            submit.pCommandBuffers = &cmd;
            VK(vkQueueSubmit(queue, 1, &submit, VK_NULL_HANDLE));
            REQUIRE(swapchain.ReleaseImage(nullptr) == XR_SUCCESS);

            TilePattern(want.data(), layers, frame * 37, format.unorm == MTLPixelFormatBGRA8Unorm);
            for (uint32_t layer = 0; layer < layers; ++layer)
            {
                FrameImageSource source = swapchain.GetLastReleasedFrameImageSource(layer);
                REQUIRE(source.IsValid() && source.sync.kind == FrameSyncKind::HostFence);
                REQUIRE(source.sync.WaitForHostReady(5'000'000'000ull));
                id<MTLTexture> texture = (__bridge id<MTLTexture>)source.GetImage();
                REQUIRE(texture.pixelFormat == format.mtl && texture.width == kWidth && texture.height == kHeight);
                const uint8_t* expected = want.data() + kLayerBytes * layer;
                for (id<MTLBuffer> got : {ReadWithShader(texture, format, 1), ReadWithBlit(texture, 1)})
                {
                    const Mismatch m = Compare(static_cast<uint8_t*>(got.contents), expected, 1);
                    if (m.pixels)
                        printf("    frame %u layer %u: %llu wrong pixels\n", frame, layer, m.pixels);
                    ok &= m.pixels == 0;
                }
                ++checked;
            }
        }
        VK(vkDeviceWaitIdle(device));
        for (VkImageView view : views)
            vkDestroyImageView(device, view, nullptr);
        REQUIRE(swapchain.PrepareForDestroy() == XR_SUCCESS);
    }
    printf("%s %-11s layers=%u snapshots=%u export-calls=%d heap-calls=%d\n", ok ? "PASS" : "FAIL", format.name,
           layers, checked, calls["vkExportMetalObjectsEXT"], calls["vkGetMemoryMetalHandleEXT"]);
    return ok;
}
} // namespace

int main()
{
    setvbuf(stdout, nullptr, _IONBF, 0);
    uint32_t failures = 0;
    @autoreleasepool
    {
        InitMetal();
        InitDevice();
    }
    for (const Format& format : kFormats)
        for (uint32_t layers : {1u, 2u})
            @autoreleasepool
            {
                failures += !RunCase(format, layers);
            }
    printf("8 cases, %u failed\n", failures);
    return failures ? 1 : 0;
}
