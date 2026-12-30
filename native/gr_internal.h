#pragma once
#define VK_USE_PLATFORM_METAL_EXT
#include <vulkan/vulkan.hpp>

#include <nvrhi/nvrhi.h>
#include <nvrhi/vulkan.h>

#include <cstdio>
#include <memory>
#include <vector>

#include "gr.h"

struct gr_target {
    nvrhi::TextureHandle texture;
};

struct MessageCallback : nvrhi::IMessageCallback {
    int errors = 0;
    void message(nvrhi::MessageSeverity severity, const char* text) override {
        if (severity >= nvrhi::MessageSeverity::Error) errors++;
        fprintf(stderr, "nvrhi: %s\n", text);
    }
};

struct gr_context {
    MessageCallback messages;
    vk::Instance instance;
    vk::PhysicalDevice physicalDevice;
    vk::Device device;
    vk::Queue queue;
    uint32_t queueFamily = 0;
    vk::PhysicalDeviceDriverProperties driver;
    vk::PhysicalDeviceProperties properties;

    nvrhi::vulkan::DeviceHandle vulkanDevice;
    nvrhi::DeviceHandle nvrhi;
    nvrhi::CommandListHandle commands;

    vk::SurfaceKHR surface;
    vk::SwapchainKHR swapchain;
    std::vector<std::unique_ptr<gr_target>> images;
    std::vector<vk::Semaphore> presentSemaphores;
    vk::Semaphore acquireSemaphore;
    uint32_t imageIndex = 0;
};

// OpenXR replaces this to create the instance and device through the runtime.
struct DeviceFactory {
    using Extensions = std::vector<const char*>;
    virtual ~DeviceFactory() = default;
    virtual vk::Instance createInstance(const vk::InstanceCreateInfo& info);
    virtual std::vector<vk::PhysicalDevice> physicalDevices(vk::Instance instance);
    // extensions receives every extension the device was created with
    virtual vk::Device createDevice(vk::PhysicalDevice physicalDevice, const vk::DeviceCreateInfo& info,
                                    Extensions& extensions);
};

std::unique_ptr<gr_context> createContext(gr_window* window, DeviceFactory& factory);
nvrhi::TextureDesc colorDesc(uint32_t width, uint32_t height, nvrhi::ResourceStates state);
std::unique_ptr<gr_target> makeTarget(gr_context* ctx, nvrhi::TextureHandle texture);

// Exceptions must not cross into Zig.
template <typename F>
auto guard(F&& body) -> decltype(body()) {
    try {
        return body();
    } catch (const std::exception& error) {
        fprintf(stderr, "gr: %s\n", error.what());
        return {};
    }
}
