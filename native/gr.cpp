#include "gr_internal.h"

#include <nvrhi/validation.h>

#include <algorithm>
#include <cstdlib>
#include <cstring>

#include "window.h"

VULKAN_HPP_DEFAULT_DISPATCH_LOADER_DYNAMIC_STORAGE

std::unique_ptr<gr_target> makeTarget(gr_context*, nvrhi::TextureHandle texture) {
    auto target = std::make_unique<gr_target>();
    target->texture = texture;
    return target;
}

nvrhi::TextureDesc colorDesc(uint32_t width, uint32_t height, nvrhi::ResourceStates state) {
    return nvrhi::TextureDesc()
        .setWidth(width)
        .setHeight(height)
        .setFormat(nvrhi::Format::BGRA8_UNORM)
        .setIsRenderTarget(true)
        .enableAutomaticStateTracking(state);
}

static void createSwapchain(gr_context* ctx) {
    auto caps = ctx->physicalDevice.getSurfaceCapabilitiesKHR(ctx->surface);
    uint32_t count = std::max(caps.minImageCount, 3u);
    if (caps.maxImageCount) count = std::min(count, caps.maxImageCount);

    ctx->swapchain = ctx->device.createSwapchainKHR(vk::SwapchainCreateInfoKHR()
        .setSurface(ctx->surface)
        .setMinImageCount(count)
        .setImageFormat(vk::Format::eB8G8R8A8Unorm)
        .setImageColorSpace(vk::ColorSpaceKHR::eSrgbNonlinear)
        .setImageExtent(caps.currentExtent)
        .setImageArrayLayers(1)
        .setImageUsage(vk::ImageUsageFlagBits::eColorAttachment |
                       vk::ImageUsageFlagBits::eTransferSrc |
                       vk::ImageUsageFlagBits::eTransferDst)
        .setPreTransform(caps.currentTransform)
        .setCompositeAlpha(vk::CompositeAlphaFlagBitsKHR::eOpaque)
        .setPresentMode(vk::PresentModeKHR::eFifo)
        .setClipped(true));

    auto desc = colorDesc(caps.currentExtent.width, caps.currentExtent.height,
                          nvrhi::ResourceStates::Present);
    for (vk::Image image : ctx->device.getSwapchainImagesKHR(ctx->swapchain)) {
        auto texture = ctx->nvrhi->createHandleForNativeTexture(
            nvrhi::ObjectTypes::VK_Image, nvrhi::Object(VkImage(image)), desc);
        ctx->images.push_back(makeTarget(ctx, texture));
        ctx->presentSemaphores.push_back(ctx->device.createSemaphore({}));
    }
    ctx->acquireSemaphore = ctx->device.createSemaphore({});
}

vk::Instance DeviceFactory::createInstance(const vk::InstanceCreateInfo& info) {
    return vk::createInstance(info);
}

std::vector<vk::PhysicalDevice> DeviceFactory::physicalDevices(vk::Instance instance) {
    return instance.enumeratePhysicalDevices();
}

vk::Device DeviceFactory::createDevice(vk::PhysicalDevice physicalDevice, const vk::DeviceCreateInfo& info,
                                       Extensions&) {
    return physicalDevice.createDevice(info);
}

static void init(gr_context* ctx, gr_window* window, DeviceFactory& factory) {
    // only the driver inside the app bundle may load
    setenv("VK_DRIVER_FILES", (std::string(gr_app_resources()) + "/vulkan/icd.d/libkosmickrisp_icd.json").c_str(), 1);

    VULKAN_HPP_DEFAULT_DISPATCHER.init(vkGetInstanceProcAddr);

    std::vector<const char*> instanceExtensions;
    std::vector<const char*> deviceExtensions;
    if (window) {
        instanceExtensions = {VK_KHR_SURFACE_EXTENSION_NAME, VK_EXT_METAL_SURFACE_EXTENSION_NAME};
        deviceExtensions = {VK_KHR_SWAPCHAIN_EXTENSION_NAME};
    }

    auto app = vk::ApplicationInfo().setPApplicationName("goingraw").setApiVersion(VK_API_VERSION_1_3);
    ctx->instance = factory.createInstance(vk::InstanceCreateInfo()
        .setPApplicationInfo(&app)
        .setPEnabledExtensionNames(instanceExtensions));
    VULKAN_HPP_DEFAULT_DISPATCHER.init(ctx->instance);

    for (auto candidate : factory.physicalDevices(ctx->instance)) {
        auto chain = candidate.getProperties2<vk::PhysicalDeviceProperties2,
                                              vk::PhysicalDeviceDriverProperties>();
        auto driver = chain.get<vk::PhysicalDeviceDriverProperties>();
        if (driver.driverID != vk::DriverId::eMesaKosmickrisp) continue;
        ctx->physicalDevice = candidate;
        ctx->driver = driver;
        ctx->properties = chain.get<vk::PhysicalDeviceProperties2>().properties;
    }
    if (!ctx->physicalDevice) throw std::runtime_error("no KosmicKrisp device found");

    auto families = ctx->physicalDevice.getQueueFamilyProperties();
    while (!(families.at(ctx->queueFamily).queueFlags & vk::QueueFlagBits::eGraphics))
        ctx->queueFamily++;

    float priority = 1.0f;
    auto queueInfo = vk::DeviceQueueCreateInfo()
        .setQueueFamilyIndex(ctx->queueFamily)
        .setQueueCount(1)
        .setPQueuePriorities(&priority);
    auto features13 = vk::PhysicalDeviceVulkan13Features()
        .setDynamicRendering(true)
        .setSynchronization2(true)
        .setShaderDemoteToHelperInvocation(true);
    auto features12 = vk::PhysicalDeviceVulkan12Features()
        .setTimelineSemaphore(true)
        .setPNext(&features13);
    auto features = vk::PhysicalDeviceFeatures().setSamplerAnisotropy(true);
    ctx->device = factory.createDevice(ctx->physicalDevice, vk::DeviceCreateInfo()
        .setPNext(&features12)
        .setPEnabledFeatures(&features)
        .setQueueCreateInfos(queueInfo)
        .setPEnabledExtensionNames(deviceExtensions), deviceExtensions);
    VULKAN_HPP_DEFAULT_DISPATCHER.init(ctx->device);
    ctx->queue = ctx->device.getQueue(ctx->queueFamily, 0);

    nvrhi::vulkan::DeviceDesc desc;
    desc.errorCB = &ctx->messages;
    desc.instance = ctx->instance;
    desc.physicalDevice = ctx->physicalDevice;
    desc.device = ctx->device;
    desc.graphicsQueue = ctx->queue;
    desc.graphicsQueueIndex = int(ctx->queueFamily);
    desc.instanceExtensions = instanceExtensions.data();
    desc.numInstanceExtensions = instanceExtensions.size();
    desc.deviceExtensions = deviceExtensions.data();
    desc.numDeviceExtensions = deviceExtensions.size();
    ctx->vulkanDevice = nvrhi::vulkan::createDevice(desc);
#ifndef NDEBUG
    ctx->nvrhi = nvrhi::validation::createValidationLayer(ctx->vulkanDevice);
#else
    if (std::getenv("GR_NVRHI_VALIDATION"))
        ctx->nvrhi = nvrhi::validation::createValidationLayer(ctx->vulkanDevice);
    else
        ctx->nvrhi = ctx->vulkanDevice;
#endif
    ctx->commands = ctx->nvrhi->createCommandList();

    if (window) {
        ctx->surface = ctx->instance.createMetalSurfaceEXT(vk::MetalSurfaceCreateInfoEXT()
            .setPLayer(static_cast<CAMetalLayer*>(gr_window_layer(window))));
        if (!ctx->physicalDevice.getSurfaceSupportKHR(ctx->queueFamily, ctx->surface))
            throw std::runtime_error("graphics queue cannot present");
        createSwapchain(ctx);
    }
}

std::unique_ptr<gr_context> createContext(gr_window* window, DeviceFactory& factory) {
    auto ctx = std::make_unique<gr_context>();
    init(ctx.get(), window, factory);
    return ctx;
}

gr_context* gr_create(gr_window* window) {
    return guard([&]() -> gr_context* {
        DeviceFactory factory;
        return createContext(window, factory).release();
    });
}

void gr_destroy(gr_context* ctx) {
    if (!ctx) return;
    ctx->device.waitIdle();
    ctx->images.clear();
    ctx->commands = nullptr;
    ctx->nvrhi->runGarbageCollection();
    ctx->nvrhi = nullptr;
    ctx->vulkanDevice = nullptr;
    for (auto semaphore : ctx->presentSemaphores) ctx->device.destroySemaphore(semaphore);
    if (ctx->acquireSemaphore) ctx->device.destroySemaphore(ctx->acquireSemaphore);
    if (ctx->swapchain) ctx->device.destroySwapchainKHR(ctx->swapchain);
    if (ctx->surface) ctx->instance.destroySurfaceKHR(ctx->surface);
    ctx->device.destroy();
    ctx->instance.destroy();
    delete ctx;
}

const char* gr_driver_name(const gr_context* ctx) { return ctx->driver.driverName.data(); }
const char* gr_device_name(const gr_context* ctx) { return ctx->properties.deviceName.data(); }
int gr_error_count(const gr_context* ctx) { return ctx->messages.errors; }

gr_target* gr_target_create(gr_context* ctx, uint32_t width, uint32_t height) {
    auto texture = ctx->nvrhi->createTexture(
        colorDesc(width, height, nvrhi::ResourceStates::RenderTarget));
    if (!texture) return nullptr;
    return makeTarget(ctx, texture).release();
}

void gr_target_destroy(gr_target* target) { delete target; }

void gr_target_size(const gr_target* target, uint32_t* width, uint32_t* height) {
    *width = target->texture->getDesc().width;
    *height = target->texture->getDesc().height;
}

gr_target* gr_acquire(gr_context* ctx) {
    return guard([&]() -> gr_target* {
        ctx->imageIndex = ctx->device.acquireNextImageKHR(
            ctx->swapchain, UINT64_MAX, ctx->acquireSemaphore).value;
        ctx->vulkanDevice->queueWaitForSemaphore(
            nvrhi::CommandQueue::Graphics, ctx->acquireSemaphore, 0);
        return ctx->images[ctx->imageIndex].get();
    });
}

int gr_present(gr_context* ctx) {
    return guard([&]() -> int {
        vk::Semaphore ready = ctx->presentSemaphores[ctx->imageIndex];
        ctx->vulkanDevice->queueSignalSemaphore(nvrhi::CommandQueue::Graphics, ready, 0);
        // NVRHI attaches the signal to the next submission
        ctx->commands->open();
        ctx->commands->close();
        ctx->nvrhi->executeCommandList(ctx->commands);

        (void)ctx->queue.presentKHR(vk::PresentInfoKHR()
            .setWaitSemaphores(ready)
            .setSwapchains(ctx->swapchain)
            .setImageIndices(ctx->imageIndex));
        ctx->nvrhi->waitForIdle();
        ctx->nvrhi->runGarbageCollection();
        return 1;
    });
}

void gr_wait_idle(gr_context* ctx) { ctx->nvrhi->waitForIdle(); }

int gr_read(gr_context* ctx, gr_target* target, uint8_t* out) {
    const auto& desc = target->texture->getDesc();
    auto staging = ctx->nvrhi->createStagingTexture(desc, nvrhi::CpuAccessMode::Read);
    ctx->commands->open();
    ctx->commands->copyTexture(staging, {}, target->texture, {});
    ctx->commands->close();
    ctx->nvrhi->executeCommandList(ctx->commands);
    ctx->nvrhi->waitForIdle();

    size_t pitch = 0;
    auto data = static_cast<const uint8_t*>(
        ctx->nvrhi->mapStagingTexture(staging, {}, nvrhi::CpuAccessMode::Read, &pitch));
    if (!data) return 0;
    for (uint32_t y = 0; y < desc.height; y++)
        memcpy(out + size_t(y) * desc.width * 4, data + y * pitch, desc.width * 4);
    ctx->nvrhi->unmapStagingTexture(staging);
    return 1;
}
