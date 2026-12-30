#include "gr_internal.h"

#define XR_NO_PROTOTYPES
#define XR_USE_GRAPHICS_API_VULKAN
#define XR_USE_TIMESPEC
#include <time.h>
#include <openxr/openxr.h>
#include <openxr/openxr_platform.h>
#include <openxr/openxr_reflection.h>

#include <dlfcn.h>
#include <unistd.h>

#include <algorithm>
#include <cmath>
#include <cstdlib>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <iterator>
#include <optional>
#include <stdexcept>
#include <string>

#include "placement.h"
#include "window.h"
#include "xr.h"

#define XR_FUNCTIONS(X)                                                                          \
    X(DestroyInstance) X(GetInstanceProperties) X(GetSystem) X(GetSystemProperties)              \
    X(GetVulkanGraphicsRequirements2KHR) X(CreateVulkanInstanceKHR)                              \
    X(GetVulkanGraphicsDevice2KHR) X(CreateVulkanDeviceKHR)                                      \
    X(CreateSession) X(DestroySession) X(BeginSession) X(EndSession) X(RequestExitSession)       \
    X(PollEvent) X(CreateReferenceSpace) X(DestroySpace) X(EnumerateViewConfigurationViews)      \
    X(EnumerateSwapchainFormats) X(CreateSwapchain) X(DestroySwapchain)                          \
    X(EnumerateSwapchainImages) X(AcquireSwapchainImage) X(WaitSwapchainImage)                   \
    X(ReleaseSwapchainImage) X(WaitFrame) X(BeginFrame) X(EndFrame) X(LocateViews)               \
    X(StringToPath) X(PathToString) X(CreateActionSet) X(CreateAction) X(CreateActionSpace)      \
    X(SuggestInteractionProfileBindings) X(AttachSessionActionSets) X(SyncActions)               \
    X(ApplyHapticFeedback) X(GetActionStateBoolean) X(GetActionStateFloat) X(GetActionStateVector2f) X(LocateSpace) X(GetCurrentInteractionProfile)

struct Eye {
    XrSwapchain swapchain = XR_NULL_HANDLE;
    XrExtent2Di size;
    std::vector<std::unique_ptr<gr_target>> targets;
};

struct Hand {
    const char* name;
    XrPath path;
    XrSpace grip, aim;
};

typedef XrResult(XRAPI_PTR* SubmitHeadsetAudio)(XrSession, const float* stereo, uint32_t frames, XrBool32* taken);

struct gr_xr {
#define X(name) PFN_xr##name name = nullptr;
    XR_FUNCTIONS(X)
#undef X
    XrInstance instance = XR_NULL_HANDLE;
    XrSystemId system = XR_NULL_SYSTEM_ID;
    XrSession session = XR_NULL_HANDLE;
    SubmitHeadsetAudio submitAudio = nullptr;
    XrSpace head = XR_NULL_HANDLE, local = XR_NULL_HANDLE;
    XrSpace space = XR_NULL_HANDLE; // the scene: in LOCAL, at the head's position and yaw when placed
    XrSpace stage = XR_NULL_HANDLE; // its floor gives the head's height; null if the runtime has none
    Placement placement;
    XrTime trackedSince = 0;
    XrTime recentreAt = 0;
    bool running = false;
    bool focused = false;
    bool done = false;

    XrActionSet actions;
    XrAction gripPose, aimPose, trigger, squeeze, primary, secondary, stick, stickPress, haptic;
    PFN_xrConvertTimespecTimeToTimeKHR convertTime = nullptr; // null if the runtime lacks it
    bool predictHands = true;
    bool verbose = false;
    std::string runtimeName;
    std::string liveSettings;
    bool oxrsys = false;
    Hand hands[2] = {{"left"}, {"right"}};

    gr_context* ctx = nullptr;
    Eye eyes[2];
    XrView views[2];
    XrTime displayTime = 0;
    bool rendered = false;
};

static const char* resultName(XrResult result) {
    switch (result) {
#define X(name, value) case name: return #name;
        XR_LIST_ENUM_XrResult(X)
#undef X
        default: return "unknown XrResult";
    }
}

static void check(XrResult result, const char* call) {
    if (XR_FAILED(result)) throw std::runtime_error(std::string(call) + ": " + resultName(result));
}

#define XR(name, ...) check(xr->name(__VA_ARGS__), "xr" #name)

// The project folder while the app is still in its zig-out, else empty.
static std::filesystem::path projectFolder(const std::filesystem::path& resources) {
    const auto parent = resources.parent_path().parent_path().parent_path();
    return parent.filename() == "zig-out" && std::filesystem::exists(parent.parent_path() / "build.zig")
               ? parent.parent_path() : std::filesystem::path();
}

// Picks the runtime inside the app on macOS, unless XR_RUNTIME_JSON names one. Tells whether it is an OXRSys.
static bool chooseRuntime(const std::filesystem::path& resources) {
    const char* runtime = getenv("XR_RUNTIME_JSON");
#ifdef __APPLE__
    if (!runtime || !*runtime) {
        setenv("XR_RUNTIME_JSON", (resources / "openxr/oxrsys-runtime.json").c_str(), 1);
        return true;
    }
#endif
    if (!runtime) return false;
    std::ifstream file(runtime);
    const std::string manifest(std::istreambuf_iterator<char>(file), {});
    return manifest.find("OXRSys") != std::string::npos;
}

// OXRSys reads these variables when it loads, so they reach only this process and its children.
// It gets a copy of the settings, which the user can change while it runs. Returns that copy's path, or nothing.
static std::string configureOXRSys(const std::filesystem::path& resources, const char* config, bool verbose) {
    const auto project = projectFolder(resources);
    if (!config) config = getenv("OXRSYS_CONFIG_FILE");
    const auto path = config && *config ? std::filesystem::absolute(config)
                      : project.empty() ? resources / "oxrsys.toml"
                                        : project / "config/oxrsys.toml";
    if (!std::filesystem::is_regular_file(path) || access(path.c_str(), R_OK) != 0)
        throw std::runtime_error("cannot read the settings file " + path.string() +
                                 "; restore it or choose another with --config FILE");
    const char* home = getenv("HOME");
    const auto logs = !project.empty() ? project / "out" : std::filesystem::path(home ? home : "/tmp") / "Library/Logs/Goingraw";
    const char* chosen = getenv("OXRSYS_LOG_DIR");
    if (!chosen || !*chosen) setenv("OXRSYS_LOG_DIR", logs.c_str(), 1);
    if (verbose) setenv("OXRSYS_VERBOSE", "1", 1);

    const auto live = std::filesystem::absolute(getenv("OXRSYS_LOG_DIR")) / "oxrsys-live.toml";
    std::error_code error;
    std::filesystem::create_directories(live.parent_path(), error);
    const bool copied = !std::filesystem::equivalent(path, live, error) &&
        std::filesystem::copy_file(path, live, std::filesystem::copy_options::overwrite_existing, error);
    setenv("OXRSYS_CONFIG_FILE", copied ? live.c_str() : path.c_str(), 1);
    fprintf(stderr, "vr: settings from %s\n", path.c_str());
    if (!copied) fprintf(stderr, "vr: they cannot change while running: cannot write %s\n", live.c_str());
    return copied ? live.string() : std::string();
}

static PFN_xrGetInstanceProcAddr loadOpenXR() {
    void* loader = dlopen("@loader_path/libopenxr_loader.dylib", RTLD_NOW | RTLD_LOCAL);
    if (!loader) throw std::runtime_error(dlerror());
    return reinterpret_cast<PFN_xrGetInstanceProcAddr>(dlsym(loader, "xrGetInstanceProcAddr"));
}

static void createInstance(gr_xr* xr) {
    auto getProc = loadOpenXR();
    auto load = [&](const char* name, auto& function) {
        check(getProc(xr->instance, name, reinterpret_cast<PFN_xrVoidFunction*>(&function)), name);
    };

    PFN_xrEnumerateInstanceExtensionProperties enumerate;
    load("xrEnumerateInstanceExtensionProperties", enumerate);
    uint32_t count = 0;
    XrResult result = enumerate(nullptr, 0, &count, nullptr);
    if (XR_FAILED(result))
        throw std::runtime_error(std::string("cannot load the OpenXR runtime ") +
                                 (getenv("XR_RUNTIME_JSON") ? getenv("XR_RUNTIME_JSON") : "") + ": " + resultName(result));
    std::vector<XrExtensionProperties> available(count, {XR_TYPE_EXTENSION_PROPERTIES});
    check(enumerate(nullptr, count, &count, available.data()), "xrEnumerateInstanceExtensionProperties");
    auto supports = [&](const char* name) {
        return std::any_of(available.begin(), available.end(),
                           [&](const auto& extension) { return !strcmp(extension.extensionName, name); });
    };
    std::vector<const char*> extensions{XR_KHR_VULKAN_ENABLE2_EXTENSION_NAME};
    if (!supports(extensions[0]))
        throw std::runtime_error(std::string("the OpenXR runtime does not support ") + extensions[0]);
    const bool hasTime = supports(XR_KHR_CONVERT_TIMESPEC_TIME_EXTENSION_NAME);
    if (hasTime) extensions.push_back(XR_KHR_CONVERT_TIMESPEC_TIME_EXTENSION_NAME);
    // optional: without it the app's sound stays on the Mac
    const bool hasAudio = supports("XR_OXRSYS_headset_audio");
    if (hasAudio) extensions.push_back("XR_OXRSYS_headset_audio");

    XrInstanceCreateInfo info{XR_TYPE_INSTANCE_CREATE_INFO};
    strcpy(info.applicationInfo.applicationName, "goingraw");
    info.applicationInfo.apiVersion = XR_API_VERSION_1_1;
    info.enabledExtensionCount = uint32_t(extensions.size());
    info.enabledExtensionNames = extensions.data();
    PFN_xrCreateInstance create;
    load("xrCreateInstance", create);
    check(create(&info, &xr->instance), "xrCreateInstance");
#define X(name) load("xr" #name, xr->name);
    XR_FUNCTIONS(X)
#undef X
    if (hasTime) load("xrConvertTimespecTimeToTimeKHR", xr->convertTime);
    if (hasAudio) load("xrSubmitHeadsetAudioOXRSYS", xr->submitAudio);

    XrInstanceProperties runtime{XR_TYPE_INSTANCE_PROPERTIES};
    XR(GetInstanceProperties, xr->instance, &runtime);
    XrSystemGetInfo getSystem{XR_TYPE_SYSTEM_GET_INFO};
    getSystem.formFactor = XR_FORM_FACTOR_HEAD_MOUNTED_DISPLAY;
    result = xr->GetSystem(xr->instance, &getSystem, &xr->system);
    if (result == XR_ERROR_FORM_FACTOR_UNAVAILABLE)
        throw std::runtime_error(std::string("no headset is connected to ") + runtime.runtimeName);
    check(result, "xrGetSystem");
    XrSystemProperties system{XR_TYPE_SYSTEM_PROPERTIES};
    XR(GetSystemProperties, xr->instance, xr->system, &system);
    xr->runtimeName = runtime.runtimeName;
    fprintf(stderr, "vr: runtime %s, system %s\n", runtime.runtimeName, system.systemName);
}

// The runtime adds device extensions of its own, so its vkCreateDevice call is recorded.
static PFN_vkCreateDevice createVulkanDevice;
static std::vector<std::string> enabledDeviceExtensions;

static VKAPI_ATTR VkResult VKAPI_CALL recordCreateDevice(VkPhysicalDevice physicalDevice,
                                                         const VkDeviceCreateInfo* info,
                                                         const VkAllocationCallbacks* allocator, VkDevice* device) {
    enabledDeviceExtensions.assign(info->ppEnabledExtensionNames,
                                   info->ppEnabledExtensionNames + info->enabledExtensionCount);
    return createVulkanDevice(physicalDevice, info, allocator, device);
}

static VKAPI_ATTR PFN_vkVoidFunction VKAPI_CALL getVulkanProc(VkInstance instance, const char* name) {
    auto function = vkGetInstanceProcAddr(instance, name);
    if (!function || strcmp(name, "vkCreateDevice") != 0) return function;
    createVulkanDevice = reinterpret_cast<PFN_vkCreateDevice>(function);
    return reinterpret_cast<PFN_vkVoidFunction>(recordCreateDevice);
}

struct XrDeviceFactory : DeviceFactory {
    gr_xr* xr;
    explicit XrDeviceFactory(gr_xr* owner) : xr(owner) {}

    vk::Instance createInstance(const vk::InstanceCreateInfo& info) override {
        XrGraphicsRequirementsVulkan2KHR requirements{XR_TYPE_GRAPHICS_REQUIREMENTS_VULKAN2_KHR};
        XR(GetVulkanGraphicsRequirements2KHR, xr->instance, xr->system, &requirements);
        if (XR_MAKE_VERSION(1, 3, 0) < requirements.minApiVersionSupported)
            throw std::runtime_error("the OpenXR runtime needs a newer Vulkan than 1.3");

        XrVulkanInstanceCreateInfoKHR create{XR_TYPE_VULKAN_INSTANCE_CREATE_INFO_KHR};
        create.systemId = xr->system;
        create.pfnGetInstanceProcAddr = getVulkanProc;
        create.vulkanCreateInfo = &*info;
        VkInstance instance = VK_NULL_HANDLE;
        VkResult result = VK_SUCCESS;
        XR(CreateVulkanInstanceKHR, xr->instance, &create, &instance, &result);
        vk::detail::resultCheck(vk::Result(result), "vkCreateInstance");
        return instance;
    }

    std::vector<vk::PhysicalDevice> physicalDevices(vk::Instance instance) override {
        XrVulkanGraphicsDeviceGetInfoKHR info{XR_TYPE_VULKAN_GRAPHICS_DEVICE_GET_INFO_KHR};
        info.systemId = xr->system;
        info.vulkanInstance = instance;
        VkPhysicalDevice device = VK_NULL_HANDLE;
        XR(GetVulkanGraphicsDevice2KHR, xr->instance, &info, &device);
        return {device};
    }

    vk::Device createDevice(vk::PhysicalDevice physicalDevice, const vk::DeviceCreateInfo& info,
                            Extensions& extensions) override {
        XrVulkanDeviceCreateInfoKHR create{XR_TYPE_VULKAN_DEVICE_CREATE_INFO_KHR};
        create.systemId = xr->system;
        create.pfnGetInstanceProcAddr = getVulkanProc;
        create.vulkanPhysicalDevice = physicalDevice;
        create.vulkanCreateInfo = &*info;
        VkDevice device = VK_NULL_HANDLE;
        VkResult result = VK_SUCCESS;
        XR(CreateVulkanDeviceKHR, xr->instance, &create, &device, &result);
        vk::detail::resultCheck(vk::Result(result), "vkCreateDevice");
        extensions.clear();
        for (const auto& name : enabledDeviceExtensions) extensions.push_back(name.c_str());
        return device;
    }
};

static constexpr XrPosef identity{{0, 0, 0, 1}, {0, 0, 0}};

static XrSpace createSpace(gr_xr* xr, XrReferenceSpaceType type, const XrPosef& pose) {
    XrReferenceSpaceCreateInfo info{XR_TYPE_REFERENCE_SPACE_CREATE_INFO};
    info.referenceSpaceType = type;
    info.poseInReferenceSpace = pose;
    XrSpace space;
    XR(CreateReferenceSpace, xr->session, &info, &space);
    return space;
}

static void createSession(gr_xr* xr) {
    XrGraphicsBindingVulkan2KHR binding{XR_TYPE_GRAPHICS_BINDING_VULKAN2_KHR};
    binding.instance = xr->ctx->instance;
    binding.physicalDevice = xr->ctx->physicalDevice;
    binding.device = xr->ctx->device;
    binding.queueFamilyIndex = xr->ctx->queueFamily;
    XrSessionCreateInfo info{XR_TYPE_SESSION_CREATE_INFO};
    info.next = &binding;
    info.systemId = xr->system;
    XR(CreateSession, xr->instance, &info, &xr->session);

    xr->head = createSpace(xr, XR_REFERENCE_SPACE_TYPE_VIEW, identity);
    xr->local = createSpace(xr, XR_REFERENCE_SPACE_TYPE_LOCAL, identity);
    xr->space = createSpace(xr, XR_REFERENCE_SPACE_TYPE_LOCAL, identity);
    XrReferenceSpaceCreateInfo stage{XR_TYPE_REFERENCE_SPACE_CREATE_INFO};
    stage.referenceSpaceType = XR_REFERENCE_SPACE_TYPE_STAGE;
    stage.poseInReferenceSpace = identity;
    if (XR_FAILED(xr->CreateReferenceSpace(xr->session, &stage, &xr->stage))) xr->stage = XR_NULL_HANDLE;
}

static void createSwapchains(gr_xr* xr) {
    uint32_t count = 0;
    XR(EnumerateSwapchainFormats, xr->session, 0, &count, nullptr);
    std::vector<int64_t> formats(count);
    XR(EnumerateSwapchainFormats, xr->session, count, &count, formats.data());
    if (std::find(formats.begin(), formats.end(), VK_FORMAT_B8G8R8A8_SRGB) == formats.end())
        throw std::runtime_error("the OpenXR runtime has no BGRA8 sRGB swapchain");

    XrViewConfigurationView config[2] = {{XR_TYPE_VIEW_CONFIGURATION_VIEW}, {XR_TYPE_VIEW_CONFIGURATION_VIEW}};
    XR(EnumerateViewConfigurationViews, xr->instance, xr->system, XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO, 2,
       &count, config);

    for (int i = 0; i < 2; i++) {
        Eye& eye = xr->eyes[i];
        // OXRSys streams whole blocks of 16: any other size is resampled, which blurs text
        const uint32_t width = std::min((config[i].recommendedImageRectWidth + 15) & ~15u, config[i].maxImageRectWidth);
        const uint32_t height = std::min((config[i].recommendedImageRectHeight + 15) & ~15u, config[i].maxImageRectHeight);
        eye.size = {int32_t(width), int32_t(height)};
        // Shaders output sRGB values, so the sRGB images are written through UNORM views as on the desktop.
        XrSwapchainCreateInfo info{XR_TYPE_SWAPCHAIN_CREATE_INFO};
        info.usageFlags = XR_SWAPCHAIN_USAGE_COLOR_ATTACHMENT_BIT | XR_SWAPCHAIN_USAGE_MUTABLE_FORMAT_BIT;
        // OXRSys images can always be copied from, but it rejects the flag that asks for that
        if (!xr->oxrsys) info.usageFlags |= XR_SWAPCHAIN_USAGE_TRANSFER_SRC_BIT;
        info.format = VK_FORMAT_B8G8R8A8_SRGB;
        info.width = width;
        info.height = height;
        info.sampleCount = info.faceCount = info.arraySize = info.mipCount = 1;
        XR(CreateSwapchain, xr->session, &info, &eye.swapchain);

        XR(EnumerateSwapchainImages, eye.swapchain, 0, &count, nullptr);
        std::vector<XrSwapchainImageVulkan2KHR> images(count, {XR_TYPE_SWAPCHAIN_IMAGE_VULKAN2_KHR});
        XR(EnumerateSwapchainImages, eye.swapchain, count, &count,
           reinterpret_cast<XrSwapchainImageBaseHeader*>(images.data()));
        for (const auto& image : images)
            eye.targets.push_back(makeTarget(xr->ctx, xr->ctx->nvrhi->createHandleForNativeTexture(
                nvrhi::ObjectTypes::VK_Image, nvrhi::Object(image.image),
                colorDesc(width, height, nvrhi::ResourceStates::RenderTarget))));
    }
}

static XrPath toPath(gr_xr* xr, const std::string& text) {
    XrPath path;
    XR(StringToPath, xr->instance, text.c_str(), &path);
    return path;
}

static void createActions(gr_xr* xr) {
    XrActionSetCreateInfo set{XR_TYPE_ACTION_SET_CREATE_INFO};
    strcpy(set.actionSetName, "controllers");
    strcpy(set.localizedActionSetName, "Controllers");
    XR(CreateActionSet, xr->instance, &set, &xr->actions);
    XrPath paths[2];
    for (int i = 0; i < 2; i++)
        paths[i] = xr->hands[i].path = toPath(xr, std::string("/user/hand/") + xr->hands[i].name);

    auto createAction = [&](XrAction& action, XrActionType type, const char* name, const char* label) {
        XrActionCreateInfo info{XR_TYPE_ACTION_CREATE_INFO};
        info.actionType = type;
        strcpy(info.actionName, name);
        strcpy(info.localizedActionName, label);
        info.countSubactionPaths = 2;
        info.subactionPaths = paths;
        XR(CreateAction, xr->actions, &info, &action);
    };
    createAction(xr->gripPose, XR_ACTION_TYPE_POSE_INPUT, "grip", "Grip pose");
    createAction(xr->aimPose, XR_ACTION_TYPE_POSE_INPUT, "aim", "Aim pose");
    createAction(xr->trigger, XR_ACTION_TYPE_FLOAT_INPUT, "trigger", "Trigger");
    createAction(xr->squeeze, XR_ACTION_TYPE_FLOAT_INPUT, "squeeze", "Grab");
    createAction(xr->primary, XR_ACTION_TYPE_BOOLEAN_INPUT, "primary", "Menu (X), build or run (A)");
    createAction(xr->secondary, XR_ACTION_TYPE_BOOLEAN_INPUT, "secondary", "Settings (Y), delete or undo (B)");
    createAction(xr->stick, XR_ACTION_TYPE_VECTOR2F_INPUT, "stick", "Walk and turn");
    createAction(xr->stickPress, XR_ACTION_TYPE_BOOLEAN_INPUT, "stick_press", "Reset height");
    createAction(xr->haptic, XR_ACTION_TYPE_VIBRATION_OUTPUT, "haptic", "Vibration");

    std::vector<XrActionSuggestedBinding> bindings;
    for (const Hand& hand : xr->hands) {
        std::string input = std::string("/user/hand/") + hand.name + "/input/";
        bindings.push_back({xr->gripPose, toPath(xr, input + "grip/pose")});
        bindings.push_back({xr->aimPose, toPath(xr, input + "aim/pose")});
        bindings.push_back({xr->trigger, toPath(xr, input + "trigger/value")});
        bindings.push_back({xr->squeeze, toPath(xr, input + "squeeze/value")});
        bindings.push_back({xr->stick, toPath(xr, input + "thumbstick")});
        bindings.push_back({xr->stickPress, toPath(xr, input + "thumbstick/click")});
        bindings.push_back({xr->haptic, toPath(xr, std::string("/user/hand/") + hand.name + "/output/haptic")});
    }
    bindings.push_back({xr->primary, toPath(xr, "/user/hand/left/input/x/click")});
    bindings.push_back({xr->primary, toPath(xr, "/user/hand/right/input/a/click")});
    bindings.push_back({xr->secondary, toPath(xr, "/user/hand/left/input/y/click")});
    bindings.push_back({xr->secondary, toPath(xr, "/user/hand/right/input/b/click")});
    for (const char* profile : {"/interaction_profiles/oculus/touch_controller",
                                "/interaction_profiles/meta/touch_plus_controller"}) {
        XrInteractionProfileSuggestedBinding suggested{XR_TYPE_INTERACTION_PROFILE_SUGGESTED_BINDING};
        suggested.interactionProfile = toPath(xr, profile);
        suggested.countSuggestedBindings = uint32_t(bindings.size());
        suggested.suggestedBindings = bindings.data();
        XR(SuggestInteractionProfileBindings, xr->instance, &suggested);
    }

    XrSessionActionSetsAttachInfo attach{XR_TYPE_SESSION_ACTION_SETS_ATTACH_INFO};
    attach.countActionSets = 1;
    attach.actionSets = &xr->actions;
    XR(AttachSessionActionSets, xr->session, &attach);
    for (Hand& hand : xr->hands) {
        XrActionSpaceCreateInfo info{XR_TYPE_ACTION_SPACE_CREATE_INFO};
        info.subactionPath = hand.path;
        info.poseInActionSpace.orientation.w = 1;
        info.action = xr->gripPose;
        XR(CreateActionSpace, xr->session, &info, &hand.grip);
        info.action = xr->aimPose;
        XR(CreateActionSpace, xr->session, &info, &hand.aim);
    }
}

gr_xr* gr_xr_create(int predict_hands, int verbose, const char* config) {
    auto xr = new gr_xr;
    xr->verbose = verbose != 0;
    bool created = guard([&] {
        const auto resources = std::filesystem::canonical(gr_app_resources());
        xr->oxrsys = chooseRuntime(resources);
        if (xr->oxrsys) xr->liveSettings = configureOXRSys(resources, config, xr->verbose);
        else if (config) fprintf(stderr, "vr: --config ignored, it is for OXRSys only\n");
        createInstance(xr);
        XrDeviceFactory factory(xr);
        xr->ctx = createContext(nullptr, factory).release();
        createSession(xr);
        createSwapchains(xr);
        createActions(xr);
        gr_xr_set_prediction(xr, predict_hands);
        if (!xr->convertTime)
            fprintf(stderr, "vr: controller prediction cannot be switched: the runtime lacks %s\n",
                    XR_KHR_CONVERT_TIMESPEC_TIME_EXTENSION_NAME);
        return true;
    });
    if (created) return xr;
    gr_xr_destroy(xr);
    return nullptr;
}

void gr_xr_destroy(gr_xr* xr) {
    if (xr->ctx) {
        for (Eye& eye : xr->eyes) eye.targets.clear();
        xr->ctx->nvrhi->waitForIdle();
        xr->ctx->nvrhi->runGarbageCollection();
    }
    for (Eye& eye : xr->eyes)
        if (eye.swapchain) xr->DestroySwapchain(eye.swapchain);
    if (xr->session) xr->DestroySession(xr->session);
    if (xr->ctx) gr_destroy(xr->ctx);
    if (xr->instance) xr->DestroyInstance(xr->instance);
    delete xr;
}

gr_context* gr_xr_context(gr_xr* xr) { return xr->ctx; }
const char* gr_xr_runtime_name(const gr_xr* xr) { return xr->runtimeName.c_str(); }
const char* gr_xr_live_settings(const gr_xr* xr) { return xr->liveSettings.empty() ? nullptr : xr->liveSettings.c_str(); }
void gr_xr_set_prediction(gr_xr* xr, int on) { xr->predictHands = on || !xr->convertTime; }

static void onSessionState(gr_xr* xr, XrSessionState state) {
    xr->focused = state == XR_SESSION_STATE_FOCUSED;
    switch (state) {
        case XR_SESSION_STATE_READY: {
            XrSessionBeginInfo begin{XR_TYPE_SESSION_BEGIN_INFO};
            begin.primaryViewConfigurationType = XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO;
            XR(BeginSession, xr->session, &begin);
            xr->running = true;
            fprintf(stderr, "vr: waiting for the headset%s\n", xr->oxrsys ? ": connect it by USB and open \"OXRSys goingraw\" on it" : "");
            break;
        }
        case XR_SESSION_STATE_STOPPING:
            xr->running = false;
            XR(EndSession, xr->session);
            break;
        case XR_SESSION_STATE_LOSS_PENDING:
            fprintf(stderr, "vr: the runtime lost the session\n");
            xr->done = true;
            break;
        case XR_SESSION_STATE_EXITING:
            xr->done = true;
            break;
        default:
            break;
    }
}

static void printProfiles(gr_xr* xr) {
    for (const Hand& hand : xr->hands) {
        XrInteractionProfileState state{XR_TYPE_INTERACTION_PROFILE_STATE};
        XR(GetCurrentInteractionProfile, xr->session, hand.path, &state);
        char name[XR_MAX_PATH_LENGTH] = "none";
        uint32_t size = 0;
        if (state.interactionProfile)
            XR(PathToString, xr->instance, state.interactionProfile, sizeof(name), &size, name);
        fprintf(stderr, "vr: %s controller %s\n", hand.name, name);
    }
}

int gr_xr_poll(gr_xr* xr) {
    return guard([&]() -> int {
        for (;;) {
            XrEventDataBuffer event{XR_TYPE_EVENT_DATA_BUFFER};
            XrResult result = xr->PollEvent(xr->instance, &event);
            check(result, "xrPollEvent");
            if (result == XR_EVENT_UNAVAILABLE) break;
            if (event.type == XR_TYPE_EVENT_DATA_SESSION_STATE_CHANGED)
                onSessionState(xr, reinterpret_cast<XrEventDataSessionStateChanged&>(event).state);
            if (event.type == XR_TYPE_EVENT_DATA_INTERACTION_PROFILE_CHANGED && xr->verbose) printProfiles(xr);
            if (event.type == XR_TYPE_EVENT_DATA_REFERENCE_SPACE_CHANGE_PENDING) {
                const auto& change = reinterpret_cast<XrEventDataReferenceSpaceChangePending&>(event);
                if (change.referenceSpaceType == XR_REFERENCE_SPACE_TYPE_LOCAL) xr->recentreAt = change.changeTime;
            }
            if (event.type == XR_TYPE_EVENT_DATA_INSTANCE_LOSS_PENDING) {
                fprintf(stderr, "vr: the OpenXR runtime is shutting down\n");
                xr->done = true;
            }
        }
        return xr->done ? GR_XR_EXIT : xr->running ? GR_XR_RUNNING : GR_XR_IDLE;
    });
}

int gr_xr_request_exit(gr_xr* xr) {
    return guard([&]() -> int {
        if (xr->running) XR(RequestExitSession, xr->session);
        else xr->done = true;
        return 1;
    });
}

static gr_pose toPose(const XrPosef& pose) {
    const auto& [q, p] = pose;
    return {{q.x, q.y, q.z, q.w}, {p.x, p.y, p.z}};
}

static void recentre(gr_xr* xr, const XrPosef& head) {
    // The sideways axis gives the yaw even when looking straight down, where the forward one flips.
    const auto& [x, y, z, w] = head.orientation;
    const float yaw = std::atan2(2 * (y * w - x * z), 1 - 2 * (y * y + z * z));
    const XrPosef pose{{0, std::sin(yaw / 2), 0, std::cos(yaw / 2)}, head.position};
    XrSpace space = createSpace(xr, XR_REFERENCE_SPACE_TYPE_LOCAL, pose);
    XR(DestroySpace, xr->space);
    xr->space = space;
}

// Above the floor, if the runtime knows where that is.
static std::optional<float> headHeight(gr_xr* xr) {
    if (!xr->stage) return {};
    XrSpaceLocation location{XR_TYPE_SPACE_LOCATION};
    XR(LocateSpace, xr->head, xr->stage, xr->displayTime, &location);
    if (!(location.locationFlags & XR_SPACE_LOCATION_POSITION_TRACKED_BIT)) return {};
    return location.pose.position.y;
}

// Keeps the scene in front of the head until the headset is worn, then only moves it on request.
static void placeScene(gr_xr* xr) {
    constexpr XrSpaceLocationFlags tracked =
        XR_SPACE_LOCATION_ORIENTATION_VALID_BIT | XR_SPACE_LOCATION_POSITION_VALID_BIT |
        XR_SPACE_LOCATION_ORIENTATION_TRACKED_BIT | XR_SPACE_LOCATION_POSITION_TRACKED_BIT;
    const XrTime now = xr->displayTime;
    const bool requested = xr->recentreAt && now >= xr->recentreAt;
    if (!xr->focused || (xr->placement.placed && !requested)) return;
    XrSpaceLocation location{XR_TYPE_SPACE_LOCATION};
    XR(LocateSpace, xr->head, xr->local, now, &location);
    if ((location.locationFlags & tracked) != tracked) return;
    if (!xr->trackedSince) xr->trackedSince = now;

    const auto step = requested ? Placement::Step::Place : xr->placement.update(now, location.pose, headHeight(xr));
    if (step == Placement::Step::Stay) return;
    recentre(xr, location.pose);
    if (step == Placement::Step::Follow) return;
    if (xr->verbose && requested) fprintf(stderr, "vr: scene recentred\n");
    else if (xr->verbose)
        fprintf(stderr, "vr: scene placed %.1f s after tracking began\n",
                (now - xr->trackedSince) / 1e9);
    xr->placement.placed = true;
    xr->recentreAt = 0;
}

static XrTime currentTime(gr_xr* xr) {
    timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    XrTime time;
    check(xr->convertTime(xr->instance, &now, &time), "xrConvertTimespecTimeToTimeKHR");
    return time;
}

// The floor space if the runtime has one, else the one placed at the head.
static XrSpace sceneSpace(const gr_xr* xr) { return xr->stage ? xr->stage : xr->space; }

static bool locateHand(gr_xr* xr, XrSpace space, XrTime time, gr_pose* out) {
    constexpr XrSpaceLocationFlags valid =
        XR_SPACE_LOCATION_ORIENTATION_VALID_BIT | XR_SPACE_LOCATION_POSITION_VALID_BIT;
    XrSpaceLocation location{XR_TYPE_SPACE_LOCATION};
    XR(LocateSpace, space, sceneSpace(xr), time, &location);
    if ((location.locationFlags & valid) != valid) return false;
    *out = toPose(location.pose);
    return true;
}

static void readHands(gr_xr* xr, gr_xr_frame* frame) {
    XrActiveActionSet active{xr->actions, XR_NULL_PATH};
    XrActionsSyncInfo sync{XR_TYPE_ACTIONS_SYNC_INFO};
    sync.countActiveActionSets = 1;
    sync.activeActionSets = &active;
    XR(SyncActions, xr->session, &sync);

    auto held = [&](XrAction action, const Hand& hand) {
        XrActionStateGetInfo info{XR_TYPE_ACTION_STATE_GET_INFO};
        info.action = action;
        info.subactionPath = hand.path;
        XrActionStateBoolean state{XR_TYPE_ACTION_STATE_BOOLEAN};
        XR(GetActionStateBoolean, xr->session, &info, &state);
        return int(state.isActive && state.currentState);
    };

    const XrTime time = xr->predictHands ? xr->displayTime : currentTime(xr);
    for (int i = 0; i < 2; i++) {
        const Hand& hand = xr->hands[i];
        gr_hand& out = frame->hands[i];
        out.tracked = locateHand(xr, hand.grip, time, &out.grip) && locateHand(xr, hand.aim, time, &out.aim);
        out.predicted = xr->predictHands;
        XrActionStateGetInfo info{XR_TYPE_ACTION_STATE_GET_INFO};
        info.action = xr->trigger;
        info.subactionPath = hand.path;
        XrActionStateFloat trigger{XR_TYPE_ACTION_STATE_FLOAT};
        XR(GetActionStateFloat, xr->session, &info, &trigger);
        out.trigger = trigger.isActive ? trigger.currentState : 0.0f;
        info.action = xr->squeeze;
        XrActionStateFloat squeeze{XR_TYPE_ACTION_STATE_FLOAT};
        XR(GetActionStateFloat, xr->session, &info, &squeeze);
        out.squeeze = squeeze.isActive ? squeeze.currentState : 0.0f;
        out.primary = held(xr->primary, hand);
        out.secondary = held(xr->secondary, hand);
        out.stick_click = held(xr->stickPress, hand);
        info.action = xr->stick;
        XrActionStateVector2f stick{XR_TYPE_ACTION_STATE_VECTOR2F};
        XR(GetActionStateVector2f, xr->session, &info, &stick);
        if (stick.isActive) out.stick[0] = stick.currentState.x, out.stick[1] = stick.currentState.y;
    }
}

int gr_xr_audio(void* app, const float* stereo, uint32_t frames) {
    gr_xr* xr = static_cast<gr_xr*>(app);
    XrBool32 taken = XR_FALSE;
    if (xr->submitAudio && xr->session) xr->submitAudio(xr->session, stereo, frames, &taken);
    return taken == XR_TRUE;
}

void gr_xr_haptic(gr_xr* xr, uint32_t hand, float amplitude, float seconds) {
    if (hand > 1 || !xr->running || !(amplitude > 0)) return;
    XrHapticActionInfo info{XR_TYPE_HAPTIC_ACTION_INFO};
    info.action = xr->haptic;
    info.subactionPath = xr->hands[hand].path;
    XrHapticVibration vibration{XR_TYPE_HAPTIC_VIBRATION};
    vibration.amplitude = amplitude < 1 ? amplitude : 1;
    vibration.duration = XrDuration(double(seconds) * 1e9);
    vibration.frequency = XR_FREQUENCY_UNSPECIFIED;
    // a lost pulse is not worth ending the frame loop for
    xr->ApplyHapticFeedback(xr->session, &info, reinterpret_cast<const XrHapticBaseHeader*>(&vibration));
}

int gr_xr_begin_frame(gr_xr* xr, gr_xr_frame* frame) {
    return guard([&]() -> int {
        *frame = {};
        xr->rendered = false;
        XrFrameState state{XR_TYPE_FRAME_STATE};
        XR(WaitFrame, xr->session, nullptr, &state);
        XR(BeginFrame, xr->session, nullptr);
        xr->displayTime = frame->time = state.predictedDisplayTime;
        frame->period = state.predictedDisplayPeriod;
        placeScene(xr);

        constexpr XrViewStateFlags valid = XR_VIEW_STATE_ORIENTATION_VALID_BIT | XR_VIEW_STATE_POSITION_VALID_BIT;
        XrViewLocateInfo info{XR_TYPE_VIEW_LOCATE_INFO};
        info.viewConfigurationType = XR_VIEW_CONFIGURATION_TYPE_PRIMARY_STEREO;
        info.displayTime = xr->displayTime;
        info.space = sceneSpace(xr);
        XrViewState viewState{XR_TYPE_VIEW_STATE};
        uint32_t count = 0;
        for (XrView& view : xr->views) view = {XR_TYPE_VIEW};
        XR(LocateViews, xr->session, &info, &viewState, 2, &count, xr->views);
        for (int i = 0; i < 2; i++) {
            const XrFovf& fov = xr->views[i].fov;
            frame->views[i] = {toPose(xr->views[i].pose),
                               {fov.angleLeft, fov.angleRight, fov.angleUp, fov.angleDown}};
        }
        frame->should_render = state.shouldRender && (viewState.viewStateFlags & valid) == valid;
        frame->stage = xr->stage != XR_NULL_HANDLE;
        XrSpaceLocation head{XR_TYPE_SPACE_LOCATION};
        XR(LocateSpace, xr->head, sceneSpace(xr), xr->displayTime, &head);
        constexpr XrSpaceLocationFlags located =
            XR_SPACE_LOCATION_ORIENTATION_VALID_BIT | XR_SPACE_LOCATION_POSITION_VALID_BIT;
        frame->head = (head.locationFlags & located) == located ? toPose(head.pose) : frame->views[0].pose;
        readHands(xr, frame);
        return 1;
    });
}

gr_target* gr_xr_acquire(gr_xr* xr, uint32_t eye) {
    return guard([&]() -> gr_target* {
        uint32_t index = 0;
        XR(AcquireSwapchainImage, xr->eyes[eye].swapchain, nullptr, &index);
        XrSwapchainImageWaitInfo wait{XR_TYPE_SWAPCHAIN_IMAGE_WAIT_INFO};
        wait.timeout = XR_INFINITE_DURATION;
        XR(WaitSwapchainImage, xr->eyes[eye].swapchain, &wait);
        return xr->eyes[eye].targets[index].get();
    });
}

int gr_xr_release(gr_xr* xr, uint32_t eye) {
    return guard([&]() -> int {
        XR(ReleaseSwapchainImage, xr->eyes[eye].swapchain, nullptr);
        xr->rendered = eye == 1;
        return 1;
    });
}

int gr_xr_end_frame(gr_xr* xr) {
    return guard([&]() -> int {
        XrCompositionLayerProjectionView views[2];
        for (int i = 0; i < 2; i++) {
            views[i] = {XR_TYPE_COMPOSITION_LAYER_PROJECTION_VIEW};
            views[i].pose = xr->views[i].pose;
            views[i].fov = xr->views[i].fov;
            views[i].subImage.swapchain = xr->eyes[i].swapchain;
            views[i].subImage.imageRect.extent = xr->eyes[i].size;
        }
        XrCompositionLayerProjection projection{XR_TYPE_COMPOSITION_LAYER_PROJECTION};
        projection.space = sceneSpace(xr);
        projection.viewCount = 2;
        projection.views = views;
        const auto* layer = reinterpret_cast<const XrCompositionLayerBaseHeader*>(&projection);

        XrFrameEndInfo info{XR_TYPE_FRAME_END_INFO};
        info.displayTime = xr->displayTime;
        info.environmentBlendMode = XR_ENVIRONMENT_BLEND_MODE_OPAQUE;
        info.layerCount = xr->rendered ? 1 : 0;
        info.layers = &layer;
        XR(EndFrame, xr->session, &info);
        xr->ctx->nvrhi->runGarbageCollection();
        return 1;
    });
}
