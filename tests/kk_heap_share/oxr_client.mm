// A Vulkan OpenXR app plus a stand-in headset on loopback that decodes the stream and checks its colours.
#include "headset.h"

#include <openxr/openxr.h>
#include <openxr/openxr_platform.h>

#include <sstream>
#include <string>

#define XR(call)                                                      \
    do                                                                \
    {                                                                 \
        XrResult r_ = (call);                                         \
        if (r_ != XR_SUCCESS)                                         \
        {                                                             \
            printf("FATAL %s = %d (line %d)\n", #call, r_, __LINE__); \
            exit(2);                                                  \
        }                                                             \
    } while (0)

namespace
{
constexpr uint32_t kFrames = 90;
constexpr uint32_t kLastSeed = 1000;

bool CheckLast(CVPixelBufferRef last, uint32_t seed)
{
    REQUIRE(last != nullptr);
    CVPixelBufferLockBaseAddress(last, kCVPixelBufferLock_ReadOnly);
    const size_t width = CVPixelBufferGetWidth(last), height = CVPixelBufferGetHeight(last);
    const size_t stride = CVPixelBufferGetBytesPerRow(last);
    const auto* base = static_cast<const uint8_t*>(CVPixelBufferGetBaseAddress(last));
    printf("decoded size: %zux%zu\n", width, height);
    REQUIRE(width == kWidth * 2 && height == kHeight);
    uint32_t tiles = 0, wrong = 0;
    int worst = 0;
    for (uint32_t eye = 0; eye < 2; ++eye)
        for (uint32_t ty = 0; ty < kHeight / kTile; ++ty)
            for (uint32_t tx = 0; tx < kWidth / kTile; ++tx)
            {
                const uint32_t bits = TileBits(tx, ty, eye, seed);
                const uint8_t* p = base + stride * (ty * kTile + kTile / 2) +
                                   4 * (eye * kWidth + tx * kTile + kTile / 2);
                int error = 0;
                for (int c = 0; c < 3; ++c)
                    error = std::max(error, abs(int(p[2 - c]) - (bits & (1 << c) ? 255 : 0)));
                worst = std::max(worst, error);
                ++tiles;
                wrong += error > 40;
            }
    CVPixelBufferUnlockBaseAddress(last, kCVPixelBufferLock_ReadOnly);
    printf("stream colours: %u tiles, %u wrong, worst channel error %d/255\n", tiles, wrong, worst);
    return wrong == 0;
}

XrInstance xr;
XrSystemId systemId;

template <typename T> T Get(const char* name)
{
    PFN_xrVoidFunction function = nullptr;
    XR(xrGetInstanceProcAddr(xr, name, &function));
    return reinterpret_cast<T>(function);
}

std::vector<std::string> Split(const std::string& text)
{
    std::istringstream stream(text);
    std::vector<std::string> out;
    for (std::string word; stream >> word;)
        out.push_back(word);
    return out;
}

void CreateVulkan(bool v2)
{
    VkApplicationInfo app{VK_STRUCTURE_TYPE_APPLICATION_INFO};
    app.apiVersion = VK_API_VERSION_1_3;
    const char* portability = VK_KHR_PORTABILITY_ENUMERATION_EXTENSION_NAME;
    VkInstanceCreateInfo info{VK_STRUCTURE_TYPE_INSTANCE_CREATE_INFO};
    info.pApplicationInfo = &app;
    XrGraphicsRequirementsVulkanKHR requirements{XR_TYPE_GRAPHICS_REQUIREMENTS_VULKAN_KHR};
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

    if (v2)
    {
        XR(Get<PFN_xrGetVulkanGraphicsRequirements2KHR>("xrGetVulkanGraphicsRequirements2KHR")(xr, systemId,
                                                                                              &requirements));
        VkResult result;
        XrVulkanInstanceCreateInfoKHR create{XR_TYPE_VULKAN_INSTANCE_CREATE_INFO_KHR};
        create.systemId = systemId;
        create.pfnGetInstanceProcAddr = vkGetInstanceProcAddr;
        create.vulkanCreateInfo = &info;
        XR(Get<PFN_xrCreateVulkanInstanceKHR>("xrCreateVulkanInstanceKHR")(xr, &create, &instance, &result));
        XrVulkanGraphicsDeviceGetInfoKHR getInfo{XR_TYPE_VULKAN_GRAPHICS_DEVICE_GET_INFO_KHR};
        getInfo.systemId = systemId;
        getInfo.vulkanInstance = instance;
        XR(Get<PFN_xrGetVulkanGraphicsDevice2KHR>("xrGetVulkanGraphicsDevice2KHR")(xr, &getInfo, &physical));
        XrVulkanDeviceCreateInfoKHR createDevice{XR_TYPE_VULKAN_DEVICE_CREATE_INFO_KHR};
        createDevice.systemId = systemId;
        createDevice.pfnGetInstanceProcAddr = vkGetInstanceProcAddr;
        createDevice.vulkanPhysicalDevice = physical;
        createDevice.vulkanCreateInfo = &deviceInfo;
        XR(Get<PFN_xrCreateVulkanDeviceKHR>("xrCreateVulkanDeviceKHR")(xr, &createDevice, &device, &result));
    }
    else
    {
        XR(Get<PFN_xrGetVulkanGraphicsRequirementsKHR>("xrGetVulkanGraphicsRequirementsKHR")(xr, systemId,
                                                                                            &requirements));
        info.flags = VK_INSTANCE_CREATE_ENUMERATE_PORTABILITY_BIT_KHR;
        info.enabledExtensionCount = 1;
        info.ppEnabledExtensionNames = &portability;
        VK(vkCreateInstance(&info, nullptr, &instance));
        XR(Get<PFN_xrGetVulkanGraphicsDeviceKHR>("xrGetVulkanGraphicsDeviceKHR")(xr, systemId, instance, &physical));
        auto getExtensions = Get<PFN_xrGetVulkanDeviceExtensionsKHR>("xrGetVulkanDeviceExtensionsKHR");
        uint32_t size = 0;
        XR(getExtensions(xr, systemId, 0, &size, nullptr));
        std::string text(size, 0);
        XR(getExtensions(xr, systemId, size, &size, text.data()));
        text.resize(size - 1);
        printf("v1 device extensions: %s\n", text.c_str());
        const std::vector<std::string> names = Split(text);
        std::vector<const char*> pointers;
        for (const std::string& name : names)
            pointers.push_back(name.c_str());
        deviceInfo.enabledExtensionCount = uint32_t(pointers.size());
        deviceInfo.ppEnabledExtensionNames = pointers.data();
        VK(vkCreateDevice(physical, &deviceInfo, nullptr, &device));
    }
    printf("vkExportMetalObjectsEXT %s, vkGetMemoryMetalHandleEXT %s\n",
           vkGetDeviceProcAddr(device, "vkExportMetalObjectsEXT") ? "present" : "absent",
           vkGetDeviceProcAddr(device, "vkGetMemoryMetalHandleEXT") ? "present" : "absent");
    vkGetDeviceQueue(device, 0, 0, &queue);
    VkCommandPoolCreateInfo poolInfo{VK_STRUCTURE_TYPE_COMMAND_POOL_CREATE_INFO};
    VK(vkCreateCommandPool(device, &poolInfo, nullptr, &pool));
}
} // namespace

int main(int argc, char** argv)
{
    setvbuf(stdout, nullptr, _IONBF, 0);
    const bool v2 = argc > 1 && !strcmp(argv[1], "v2");
    printf("== OpenXR client, vulkan_enable%s\n", v2 ? "2" : "");
    const char* extension = v2 ? XR_KHR_VULKAN_ENABLE2_EXTENSION_NAME : XR_KHR_VULKAN_ENABLE_EXTENSION_NAME;
    XrInstanceCreateInfo instanceInfo{XR_TYPE_INSTANCE_CREATE_INFO};
    strcpy(instanceInfo.applicationInfo.applicationName, "goingraw test");
    instanceInfo.applicationInfo.apiVersion = XR_API_VERSION_1_0;
    instanceInfo.enabledExtensionCount = 1;
    instanceInfo.enabledExtensionNames = &extension;
    XR(xrCreateInstance(&instanceInfo, &xr));
    XrSystemGetInfo systemInfo{XR_TYPE_SYSTEM_GET_INFO};
    systemInfo.formFactor = XR_FORM_FACTOR_HEAD_MOUNTED_DISPLAY;
    XR(xrGetSystem(xr, &systemInfo, &systemId));
    CreateVulkan(v2);

    XrGraphicsBindingVulkanKHR binding{XR_TYPE_GRAPHICS_BINDING_VULKAN_KHR};
    binding.instance = instance;
    binding.physicalDevice = physical;
    binding.device = device;
    XrSessionCreateInfo sessionInfo{XR_TYPE_SESSION_CREATE_INFO};
    sessionInfo.next = &binding;
    sessionInfo.systemId = systemId;
    XrSession session;
    XR(xrCreateSession(xr, &sessionInfo, &session));

    XrViewConfigurationView config[2] = {{XR_TYPE_VIEW_CONFIGURATION_VIEW}, {XR_TYPE_VIEW_CONFIGURATION_VIEW}};
    uint32_t count = 0;
    XR(xrEnumerateViewConfigurationViews(xr, systemId, XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO, 2, &count, config));
    REQUIRE(config[0].recommendedImageRectWidth == kWidth && config[0].recommendedImageRectHeight == kHeight);

    XrSwapchainCreateInfo swapchainInfo{XR_TYPE_SWAPCHAIN_CREATE_INFO};
    swapchainInfo.usageFlags = XR_SWAPCHAIN_USAGE_COLOR_ATTACHMENT_BIT;
    swapchainInfo.format = VK_FORMAT_B8G8R8A8_SRGB;
    swapchainInfo.sampleCount = swapchainInfo.faceCount = swapchainInfo.mipCount = 1;
    swapchainInfo.width = kWidth;
    swapchainInfo.height = kHeight;
    swapchainInfo.arraySize = 2;
    XrSwapchain swapchain;
    XR(xrCreateSwapchain(session, &swapchainInfo, &swapchain));
    XR(xrEnumerateSwapchainImages(swapchain, 0, &count, nullptr));
    std::vector<XrSwapchainImageVulkanKHR> images(count, {XR_TYPE_SWAPCHAIN_IMAGE_VULKAN_KHR});
    XR(xrEnumerateSwapchainImages(swapchain, count, &count,
                                  reinterpret_cast<XrSwapchainImageBaseHeader*>(images.data())));
    std::vector<VkImageView> views(count * 2);
    for (uint32_t i = 0; i < count * 2; ++i)
    {
        VkImageViewCreateInfo view{VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO};
        view.image = images[i / 2].image;
        view.viewType = VK_IMAGE_VIEW_TYPE_2D;
        view.format = VK_FORMAT_B8G8R8A8_SRGB;
        view.subresourceRange = {VK_IMAGE_ASPECT_COLOR_BIT, 0, 1, i % 2, 1};
        VK(vkCreateImageView(device, &view, nullptr, &views[i]));
    }
    printf("session and colour swapchain created: %u images, 2 layers\n", count);

    XrReferenceSpaceCreateInfo spaceInfo{XR_TYPE_REFERENCE_SPACE_CREATE_INFO};
    spaceInfo.referenceSpaceType = XR_REFERENCE_SPACE_TYPE_LOCAL;
    spaceInfo.poseInReferenceSpace.orientation.w = 1;
    XrSpace space;
    XR(xrCreateReferenceSpace(session, &spaceInfo, &space));

    bool running = false;
    for (int i = 0; i < 200 && !running; ++i)
    {
        XrEventDataBuffer event{XR_TYPE_EVENT_DATA_BUFFER};
        if (xrPollEvent(xr, &event) == XR_SUCCESS && event.type == XR_TYPE_EVENT_DATA_SESSION_STATE_CHANGED &&
            reinterpret_cast<XrEventDataSessionStateChanged&>(event).state == XR_SESSION_STATE_READY)
        {
            XrSessionBeginInfo begin{XR_TYPE_SESSION_BEGIN_INFO};
            begin.primaryViewConfigurationType = XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO;
            XR(xrBeginSession(session, &begin));
            running = true;
        }
        usleep(5'000);
    }
    REQUIRE(running);

    Headset headset;
    headset.Start();
    usleep(300'000);

    uint32_t submitted = 0;
    for (uint32_t frame = 0; frame < kFrames; ++frame)
    {
        XrFrameState state{XR_TYPE_FRAME_STATE};
        XR(xrWaitFrame(session, nullptr, &state));
        XR(xrBeginFrame(session, nullptr));
        XrView eyes[2] = {{XR_TYPE_VIEW}, {XR_TYPE_VIEW}};
        XrViewLocateInfo locate{XR_TYPE_VIEW_LOCATE_INFO};
        locate.viewConfigurationType = XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO;
        locate.displayTime = state.predictedDisplayTime;
        locate.space = space;
        XrViewState viewState{XR_TYPE_VIEW_STATE};
        XR(xrLocateViews(session, &locate, &viewState, 2, &count, eyes));

        uint32_t index = 0;
        XR(xrAcquireSwapchainImage(swapchain, nullptr, &index));
        XrSwapchainImageWaitInfo wait{XR_TYPE_SWAPCHAIN_IMAGE_WAIT_INFO};
        wait.timeout = XR_INFINITE_DURATION;
        XR(xrWaitSwapchainImage(swapchain, &wait));

        const uint32_t seed = frame < kFrames / 2 ? 5 : kLastSeed;
        VkCommandBufferAllocateInfo alloc{VK_STRUCTURE_TYPE_COMMAND_BUFFER_ALLOCATE_INFO};
        alloc.commandPool = pool;
        alloc.commandBufferCount = 1;
        VkCommandBuffer cmd;
        VK(vkAllocateCommandBuffers(device, &alloc, &cmd));
        VkCommandBufferBeginInfo begin{VK_STRUCTURE_TYPE_COMMAND_BUFFER_BEGIN_INFO};
        VK(vkBeginCommandBuffer(cmd, &begin));
        Barrier(cmd, images[index].image, 2, VK_IMAGE_LAYOUT_UNDEFINED, VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL);
        for (uint32_t eye = 0; eye < 2; ++eye)
            RenderTiles(cmd, views[index * 2 + eye], eye, seed);
        VK(vkEndCommandBuffer(cmd));
        VkSubmitInfo submit{VK_STRUCTURE_TYPE_SUBMIT_INFO};
        submit.commandBufferCount = 1;
        submit.pCommandBuffers = &cmd;
        VK(vkQueueSubmit(queue, 1, &submit, VK_NULL_HANDLE));
        XR(xrReleaseSwapchainImage(swapchain, nullptr));

        XrCompositionLayerProjectionView projection[2];
        for (uint32_t eye = 0; eye < 2; ++eye)
        {
            projection[eye] = {XR_TYPE_COMPOSITION_LAYER_PROJECTION_VIEW};
            projection[eye].pose = eyes[eye].pose;
            projection[eye].fov = eyes[eye].fov;
            projection[eye].subImage.swapchain = swapchain;
            projection[eye].subImage.imageRect = {{0, 0}, {int32_t(kWidth), int32_t(kHeight)}};
            projection[eye].subImage.imageArrayIndex = eye;
        }
        XrCompositionLayerProjection layer{XR_TYPE_COMPOSITION_LAYER_PROJECTION};
        layer.space = space;
        layer.viewCount = 2;
        layer.views = projection;
        const auto* layers = reinterpret_cast<const XrCompositionLayerBaseHeader*>(&layer);
        XrFrameEndInfo end{XR_TYPE_FRAME_END_INFO};
        end.displayTime = state.predictedDisplayTime;
        end.environmentBlendMode = XR_ENVIRONMENT_BLEND_MODE_OPAQUE;
        end.layerCount = 1;
        end.layers = &layers;
        XR(xrEndFrame(session, &end));
        ++submitted;
    }
    usleep(500'000);
    headset.Stop();
    printf("frames: %u submitted, %u received, %u decoded\n", submitted, headset.frames.load(),
           headset.decoded.load());
    const bool ok = headset.decoded > kFrames / 2 && CheckLast(headset.last, kLastSeed);

    VK(vkDeviceWaitIdle(device));
    for (VkImageView view : views)
        vkDestroyImageView(device, view, nullptr);
    XR(xrDestroySwapchain(swapchain));
    XR(xrDestroySession(session));
    vkDestroyCommandPool(device, pool, nullptr);
    vkDestroyDevice(device, nullptr);
    XR(xrDestroyInstance(xr));
    vkDestroyInstance(instance, nullptr);
    printf("%s\n", ok ? "PASS" : "FAIL");
    return ok ? 0 : 1;
}
