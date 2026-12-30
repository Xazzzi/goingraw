// The frame: a shadow map, then per view a multisampled HDR pass, SSAO, bloom and a composite into the target.
// NVRHI owns the resources; the passes are recorded with Vulkan so that multisampled data never leaves the tile.
#include "gr_internal.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <cstring>

#include "font.h"
#include "gr_sky.h"
#include "image.h"
#include "window.h"

namespace {

constexpr int maxEyes = 2;
constexpr uint32_t defaultSamples = 4;
constexpr auto hdrFormat = nvrhi::Format::R11G11B10_FLOAT;
constexpr auto depthFormat = nvrhi::Format::D32;
constexpr auto outputFormat = nvrhi::Format::BGRA8_UNORM;
constexpr uint32_t shadowSize = 2048;
constexpr float shadowExtent = 14; // half the side of the near shadowed square, in metres
constexpr int shadowSpan = 4;      // times the near square, the middle one; both lie side by side in one map
constexpr float shadowDepth = 160;
constexpr uint32_t prefilterWidth = 128, prefilterHeight = 64, prefilterMips = 5;
// Sky, clouds and far shadows keep three each: two are blended on screen while the third is made.
constexpr uint32_t skyWidth = 256, skyHeight = 128, skyMips = 5;
constexpr uint32_t cloudWidth = 2048, cloudHeight = 384, cloudTileWidth = 128, cloudTileHeight = 32;
constexpr uint32_t cloudTiles = (cloudWidth / cloudTileWidth) * (cloudHeight / cloudTileHeight);
constexpr uint32_t farShadowSize = 3072, farStrips = 24, maxCasters = 8192;
const float farStep = std::cos(0.25f * 3.14159265f / 180); // the sun's movement between refreshes
constexpr float hourJump = 0.1f;
constexpr uint32_t maxVertices = 1 << 20, maxIndices = 1 << 22, maxInstances = 32768, instanceSize = 112;
constexpr uint32_t drapedMesh = 2; // src/render/meshes.zig
constexpr uint32_t maxBoards = 32, maxQuads = 16384;
constexpr uint32_t noiseSize = 64;
// depths above this are the UI's, nearer than anything in the world; see shaders/ssao.frag
constexpr float uiDepth = 0.9f;
constexpr uint32_t maxPaint = 1 << 19;
constexpr uint32_t gridX = 128, gridY = 48, gridZ = 128; // src/render/scene.zig
constexpr uint32_t gridBytes[] = {2, 4, 4};
constexpr uint32_t landSide = 512, landSamples = landSide * landSide, landSampleSize = 8; // src/terrain.zig
constexpr const char* landMaterials[] = {"leafy_grass", "brown_mud_dry", "gravelly_sand", "rock_face_03", "bark_brown_02", "pine_bark"};
constexpr const char* toolMaterials[] = {"drill", "wrench", "crowbar", "can"}; // src/render/render.zig
constexpr uint32_t texturedMesh = 4;
// leaf cards; a meadow's cards are both leaves and meadow
constexpr uint32_t leavesMesh = 8, meadowMesh = 16, woodMesh = 32;
constexpr uint32_t foliageSide = 512, foliageMips = 10, foliageLayers = 12; // src/render/foliage.zig
constexpr uint32_t pushSize = 80, postPushSize = 16;
constexpr int bloomLevels = 4; // from a quarter of the target's size down
constexpr int timerSlots = 4, maxViews = 4;
// parts of the two timed spans, in the order of render.zig's GpuTime
enum Part { partRefresh, partNearShadow, partWorld, partSsao, partBloom, partComposite, partCount };
constexpr int viewParts = partCount - partWorld;
// NVRHI names this layout in the descriptors of sampled depth textures
const auto sampledDepth = nvrhi::ResourceStates::ShaderResource | nvrhi::ResourceStates::DepthRead;

struct FrameConstants {
    float view_proj[16], world_from_view[16], view_from_world[16], light_proj[16];
    float tangents[4], camera[4], sun_direction[4], sun_color[4], environment[4];
    float sh[9][4];
    float lights[8][8];
    float far_proj[2][16];
    float far_shadow[4], haze[4], glare[4], true_sun[4], moon[4];
    float head[4];
};

struct SkyPush {
    float sun[4], ground[4];
};

struct CloudPush {
    float light[4], color[4], ambient[4], haze[4];
    int32_t tile[4];
};

struct BoardPush {
    float model[16];
    float size[2];
    uint32_t first, pad;
};

struct Mesh {
    uint32_t firstIndex, indexCount;
    int32_t vertexOffset;
    uint32_t flags;
};

struct Pipeline {
    nvrhi::GraphicsPipelineHandle handle;
    vk::Pipeline pipeline;
    vk::PipelineLayout layout;

    void create(nvrhi::IDevice* device, const nvrhi::GraphicsPipelineDesc& desc, const nvrhi::FramebufferInfo& info) {
        handle = device->createGraphicsPipeline(desc, info);
        if (!handle) throw std::runtime_error("cannot create a pipeline");
        pipeline = VkPipeline(handle->getNativeObject(nvrhi::ObjectTypes::VK_Pipeline));
        layout = VkPipelineLayout(handle->getNativeObject(nvrhi::ObjectTypes::VK_PipelineLayout));
    }
};

// Main-pass pipelines for one MSAA sample count (1, 2, or 4).
struct MainPipelines {
    bool ready = false;
    Pipeline solid, painted, ground, textured, blended, sky, glass, overlay, mask, glassCap, overlayCap;
    Pipeline leaves, wood, meadow, meadowCards;
};

uint32_t clampSamples(int msaa) {
    if (msaa <= 1) return 1;
    if (msaa <= 2) return 2;
    return 4;
}

int msaaIndex(uint32_t samples) {
    return samples <= 1 ? 0 : samples <= 2 ? 1 : 2;
}

// Textures for one size, sample count, and eye slot.
struct Screen {
    uint32_t width = 0, height = 0, samples = 4, eye = 0;
    nvrhi::TextureHandle msaaColor, msaaDepth, color, depth, ao, aoBlurred;
    nvrhi::TextureHandle bloom[bloomLevels];
    nvrhi::BindingSetHandle ssao, blur, down[bloomLevels], up[bloomLevels], composite;
};

// A thing that casts into the far shadow maps, by its box in the world.
struct Caster {
    float centre[3], half[3];
};

struct Slot {
    float sun[3];
    sky::Ambient ambient;
    float proj[16];
};

struct Timers {
    nvrhi::TimerQueryHandle shadow, views[maxViews];
    nvrhi::TimerQueryHandle frameParts[partWorld], viewPart[maxViews][viewParts];
    bool drawn[maxViews][viewParts] = {};
    int count = 0;
    bool used = false;
};

vk::ImageView imageView(nvrhi::ITexture* texture, nvrhi::Format format = nvrhi::Format::UNKNOWN) {
    return vk::ImageView(VkImageView(texture->getNativeView(
        nvrhi::ObjectTypes::VK_ImageView, format, nvrhi::AllSubresources, nvrhi::TextureDimension::Unknown)));
}

vk::DescriptorSet descriptorSet(nvrhi::IBindingSet* set) {
    return VkDescriptorSet(set->getNativeObject(nvrhi::ObjectTypes::VK_DescriptorSet));
}

vk::Buffer nativeBuffer(nvrhi::IBuffer* buffer) {
    return VkBuffer(buffer->getNativeObject(nvrhi::ObjectTypes::VK_Buffer));
}

} // namespace

struct gr_scene {
    gr_context* ctx;
    nvrhi::IDevice* device;
    nvrhi::ICommandList* commands;

    std::vector<nvrhi::ShaderHandle> shaders;
    nvrhi::BindingLayoutHandle sceneLayout, skyLayout, postLayout;
    // of each eye and each turn of the sky's maps
    nvrhi::BindingSetHandle sceneSets[maxEyes][3], skySets[maxEyes][3][3], casterSet;
    MainPipelines mainPipelines[3];
    Pipeline shadow, ssao, blur, down, up, composite;
    nvrhi::ComputePipelineHandle skyFill, filter, cloudFill;
    nvrhi::BindingSetHandle skyWrites[3][skyMips], filters[3][prefilterMips], cloudWrites[3];
    nvrhi::TextureHandle skyMaps[3], cloudMaps[3], farMaps[3];
    nvrhi::BufferHandle casterBuffer, farFrame;
    std::vector<Caster> casters;
    std::vector<gr_batch> casterBatches;
    std::vector<float> heights;
    float lowest = 0, highest = 0;

    // the sky and far shadows: slots turn, turn + 1 are shown, turn + 2 is made in `step`
    Slot slots[3];
    int turn = 0, step = -1;
    float hour = -1; // of the last frame, none yet
    int cloudTurn = 0;
    uint32_t cloudTile = 0;
    CloudPush cloudPush{};
    Pipeline woodShadow, leafShadow;

    nvrhi::BufferHandle frameBuffers[maxEyes], vertexBuffer, indexBuffer, instanceBuffer, quadBuffer, paintBuffer, landBuffer;
    nvrhi::TextureHandle landColor, landDetail, landMap, landNoise, speckle;
    nvrhi::TextureHandle toolColor, toolDetail, foliageColor, foliageDetail;
    std::vector<uint8_t> noiseValues; // of the noise cube, to bake the land's from
    nvrhi::SamplerHandle anisotropic;
    nvrhi::TextureHandle shadowMap, prefiltered, lut, font, noise;
    nvrhi::BufferHandle gridBuffer;
    nvrhi::TextureHandle grid[3];
    uint32_t gridVersion = 0;
    nvrhi::SamplerHandle linear, clamped, nearest, comparison, tiled;

    std::vector<Mesh> meshes;
    uint32_t vertexCount = 0, indexCount = 0;

    FrameConstants constants{};
    std::vector<gr_batch> batches, shade; // shade: what only casts into the near shadow map
    std::vector<gr_board> boards;
    uint32_t opaqueBatches = 0, placedBatch = 0, panelBatch = 0, pointerBatch = 0;
    float exposure = 1;
    bool paint = false;

    std::vector<std::unique_ptr<Screen>> screens;
    Timers timers[timerSlots];
    int slot = 0;
    float shadowMs = 0, viewsMs = 0, partMs[partCount] = {};
};

namespace {

nvrhi::BufferHandle createBuffer(nvrhi::IDevice* device, const char* name, uint64_t size, uint32_t stride,
                                 nvrhi::ResourceStates state) {
    auto desc = nvrhi::BufferDesc().setByteSize(size).setDebugName(name).enableAutomaticStateTracking(state);
    if (state == nvrhi::ResourceStates::ShaderResource) desc.setStructStride(stride);
    if (state == nvrhi::ResourceStates::IndexBuffer) desc.setIsIndexBuffer(true);
    if (state == nvrhi::ResourceStates::ConstantBuffer) desc.setIsConstantBuffer(true);
    return device->createBuffer(desc);
}

nvrhi::TextureHandle createTarget(nvrhi::IDevice* device, const char* name, uint32_t width, uint32_t height,
                                  nvrhi::Format format, uint32_t samples = 1) {
    const bool depth = format == depthFormat;
    const auto attachment = depth ? nvrhi::ResourceStates::DepthWrite : nvrhi::ResourceStates::RenderTarget;
    auto desc = nvrhi::TextureDesc()
        .setWidth(width)
        .setHeight(height)
        .setFormat(format)
        .setDebugName(name)
        .setIsRenderTarget(true)
        // sampled ones rest as shader resources, multisampled ones as attachments
        .enableAutomaticStateTracking(samples > 1 ? attachment : depth ? sampledDepth : nvrhi::ResourceStates::ShaderResource);
    if (samples > 1) desc.setSampleCount(samples).setDimension(nvrhi::TextureDimension::Texture2DMS);
    return device->createTexture(desc);
}

nvrhi::TextureHandle createImage(nvrhi::IDevice* device, const char* name, uint32_t width, uint32_t height,
                                 uint32_t mips, nvrhi::Format format, bool writable) {
    return device->createTexture(nvrhi::TextureDesc()
        .setWidth(width)
        .setHeight(height)
        .setMipLevels(mips)
        .setFormat(format)
        .setDebugName(name)
        .setIsUAV(writable)
        .enableAutomaticStateTracking(nvrhi::ResourceStates::ShaderResource));
}

nvrhi::GraphicsPipelineDesc basePipeline(gr_scene* s, int vs, int fs, nvrhi::IBindingLayout* layout) {
    nvrhi::GraphicsPipelineDesc desc;
    desc.VS = s->shaders[vs];
    if (fs >= 0) desc.PS = s->shaders[fs];
    desc.bindingLayouts = {layout};
    desc.renderState.rasterState.cullMode = nvrhi::RasterCullMode::None;
    desc.renderState.depthStencilState.depthFunc = nvrhi::ComparisonFunc::GreaterOrEqual;
    return desc;
}

const MainPipelines& mainPipelinesFor(gr_scene* s, uint32_t samples) {
    MainPipelines& mp = s->mainPipelines[msaaIndex(samples)];
    if (mp.ready) return mp;
    auto device = s->device;
    const auto main = nvrhi::FramebufferInfo().addColorFormat(hdrFormat).setDepthFormat(depthFormat).setSampleCount(samples);
    auto surface = [&](Pipeline& pipeline, int kind) {
        const auto constant = nvrhi::ShaderSpecialization::Int32(0, kind);
        auto desc = basePipeline(s, GR_SCENE_VERT, GR_SCENE_FRAG, s->sceneLayout);
        desc.renderState.rasterState.frontCounterClockwise = true;
        desc.renderState.rasterState.cullMode = nvrhi::RasterCullMode::Back;
        desc.PS = device->createShaderSpecialization(s->shaders[GR_SCENE_FRAG], &constant, 1);
        pipeline.create(device, desc, main);
    };
    surface(mp.solid, 0);
    surface(mp.painted, 1);
    surface(mp.ground, 2);
    surface(mp.textured, 3);
    auto desc = basePipeline(s, GR_SCENE_VERT, GR_SCENE_FRAG, s->sceneLayout);
    desc.renderState.depthStencilState.depthWriteEnable = false;
    auto& blend = desc.renderState.blendState.targets[0];
    blend.blendEnable = true;
    blend.srcBlend = nvrhi::BlendFactor::SrcAlpha;
    blend.destBlend = nvrhi::BlendFactor::InvSrcAlpha;
    mp.blended.create(device, desc, main);
    desc.VS = s->shaders[GR_BOARD_VERT];
    desc.PS = s->shaders[GR_BOARD_FRAG];
    mp.glass.create(device, desc, main);
    auto cap = desc;
    const auto capping = nvrhi::ShaderSpecialization::Int32(0, 1);
    cap.PS = device->createShaderSpecialization(s->shaders[GR_BOARD_FRAG], &capping, 1);
    cap.renderState.blendState.targets[0].blendOp = nvrhi::BlendOp::Min;
    mp.glassCap.create(device, cap, main);
    auto mask = desc;
    mask.PS = cap.PS;
    mask.renderState.depthStencilState.depthWriteEnable = true;
    mask.renderState.blendState.targets[0].colorWriteMask = nvrhi::ColorMask(0);
    mp.mask.create(device, mask, main);
    desc.renderState.depthStencilState.depthTestEnable = false;
    mp.overlay.create(device, desc, main);
    cap.renderState.depthStencilState.depthTestEnable = false;
    mp.overlayCap.create(device, cap, main);
    desc = basePipeline(s, GR_FULLSCREEN_VERT, GR_SKY_FRAG, s->skyLayout);
    desc.renderState.depthStencilState.depthWriteEnable = false;
    mp.sky.create(device, desc, main);
    // plants: their own vertex shaders, and leaf cards cut out by coverage, or by discard with one sample
    auto specialized = [&](int shader, uint32_t id, int value) {
        const auto constant = nvrhi::ShaderSpecialization::Int32(id, value);
        return device->createShaderSpecialization(s->shaders[shader], &constant, 1);
    };
    const nvrhi::ShaderSpecialization cards[] = {nvrhi::ShaderSpecialization::Int32(0, 1),
                                                 nvrhi::ShaderSpecialization::Int32(1, samples > 1)};
    auto plant = [&](Pipeline& pipeline, nvrhi::ShaderHandle vs, nvrhi::ShaderHandle fs, bool cut,
                     nvrhi::RasterCullMode cull = nvrhi::RasterCullMode::None) {
        auto d = basePipeline(s, GR_TREE_VERT, GR_LEAF_FRAG, s->sceneLayout);
        d.VS = vs;
        d.PS = fs;
        d.renderState.rasterState.frontCounterClockwise = true;
        d.renderState.rasterState.cullMode = cull;
        d.renderState.blendState.alphaToCoverageEnable = cut && samples > 1;
        pipeline.create(device, d, main);
    };
    const auto tree = specialized(GR_TREE_VERT, 0, 0);
    plant(mp.leaves, tree, specialized(GR_LEAF_FRAG, 1, samples > 1), true);
    plant(mp.wood, tree, s->shaders[GR_BARK_FRAG], false, nvrhi::RasterCullMode::Back);
    plant(mp.meadow, s->shaders[GR_MEADOW_VERT], specialized(GR_MEADOW_FRAG, 0, 0), false);
    plant(mp.meadowCards, s->shaders[GR_MEADOW_VERT], device->createShaderSpecialization(s->shaders[GR_MEADOW_FRAG], cards, 2), true);
    mp.ready = true;
    return mp;
}

void createPipelines(gr_scene* s) {
    auto device = s->device;
    auto sceneLayout = nvrhi::BindingLayoutDesc()
        .setVisibility(nvrhi::ShaderType::All)
        .addItem(nvrhi::BindingLayoutItem::ConstantBuffer(1))
        .addItem(nvrhi::BindingLayoutItem::StructuredBuffer_SRV(0))
        .addItem(nvrhi::BindingLayoutItem::StructuredBuffer_SRV(1))
        .addItem(nvrhi::BindingLayoutItem::StructuredBuffer_SRV(5))
        .addItem(nvrhi::BindingLayoutItem::StructuredBuffer_SRV(9))
        .addItem(nvrhi::BindingLayoutItem::StructuredBuffer_SRV(12))
        .addItem(nvrhi::BindingLayoutItem::Sampler(3))
        .addItem(nvrhi::BindingLayoutItem::Sampler(4))
        .addItem(nvrhi::BindingLayoutItem::ConstantBuffer(30))
        .addItem(nvrhi::BindingLayoutItem::PushConstants(0, pushSize));
    for (uint32_t slot : {2, 3, 4, 6, 8, 10, 11, 13, 14, 15, 16, 17, 18, 19, 20, 21, 30, 31, 32})
        sceneLayout.addItem(nvrhi::BindingLayoutItem::Texture_SRV(slot));
    for (uint32_t slot : {0, 1, 2}) sceneLayout.addItem(nvrhi::BindingLayoutItem::Sampler(slot));
    s->sceneLayout = device->createBindingLayout(sceneLayout);
    auto skyLayout = nvrhi::BindingLayoutDesc()
        .setVisibility(nvrhi::ShaderType::All)
        .addItem(nvrhi::BindingLayoutItem::ConstantBuffer(1))
        .addItem(nvrhi::BindingLayoutItem::Sampler(0))
        .addItem(nvrhi::BindingLayoutItem::Sampler(2));
    for (uint32_t slot : {7, 8, 19, 20, 21}) skyLayout.addItem(nvrhi::BindingLayoutItem::Texture_SRV(slot));
    s->skyLayout = device->createBindingLayout(skyLayout);
    s->postLayout = device->createBindingLayout(nvrhi::BindingLayoutDesc()
        .setVisibility(nvrhi::ShaderType::All)
        .addItem(nvrhi::BindingLayoutItem::ConstantBuffer(1))
        .addItem(nvrhi::BindingLayoutItem::Texture_SRV(0))
        .addItem(nvrhi::BindingLayoutItem::Texture_SRV(1))
        .addItem(nvrhi::BindingLayoutItem::Texture_SRV(2))
        .addItem(nvrhi::BindingLayoutItem::Texture_SRV(3))
        .addItem(nvrhi::BindingLayoutItem::Sampler(0))
        .addItem(nvrhi::BindingLayoutItem::PushConstants(0, postPushSize)));

    mainPipelinesFor(s, defaultSamples);

    auto desc = basePipeline(s, GR_SHADOW_VERT, -1, s->sceneLayout);
    desc.renderState.rasterState.frontCounterClockwise = true;
    desc.renderState.rasterState.cullMode = nvrhi::RasterCullMode::Back;
    desc.renderState.depthStencilState.depthFunc = nvrhi::ComparisonFunc::Less;
    desc.renderState.rasterState.slopeScaledDepthBias = 1.5f;
    const auto shadowed = nvrhi::FramebufferInfo().setDepthFormat(depthFormat);
    s->shadow.create(device, desc, shadowed);

    auto specialized = [&](int shader, int value) {
        const auto constant = nvrhi::ShaderSpecialization::Int32(0, value);
        return device->createShaderSpecialization(s->shaders[shader], &constant, 1);
    };
    // plants cast with their own vertex shaders
    // cull modes are set for each plant pipeline: cards are seen from both sides, wood is closed tubes
    auto tree = desc;
    tree.renderState.rasterState.cullMode = nvrhi::RasterCullMode::None;
    tree.VS = specialized(GR_TREE_VERT, 1);
    s->woodShadow.create(device, tree, shadowed);
    tree.PS = s->shaders[GR_LEAF_SHADOW_FRAG];
    s->leafShadow.create(device, tree, shadowed);

    auto post = [&](int fs, nvrhi::Format format, bool additive) {
        auto d = basePipeline(s, GR_FULLSCREEN_VERT, fs, s->postLayout);
        d.renderState.depthStencilState.depthTestEnable = false;
        d.renderState.depthStencilState.depthWriteEnable = false;
        if (additive) {
            auto& blend = d.renderState.blendState.targets[0];
            blend.blendEnable = true;
            blend.srcBlend = blend.destBlend = nvrhi::BlendFactor::One;
        }
        return std::pair{d, nvrhi::FramebufferInfo().addColorFormat(format)};
    };
    auto make = [&](Pipeline& pipeline, int fs, nvrhi::Format format, bool additive = false) {
        auto [d, info] = post(fs, format, additive);
        pipeline.create(device, d, info);
    };
    make(s->ssao, GR_SSAO_FRAG, nvrhi::Format::R8_UNORM);
    make(s->blur, GR_SSAO_BLUR_FRAG, nvrhi::Format::R8_UNORM);
    make(s->down, GR_BLOOM_DOWN_FRAG, hdrFormat);
    make(s->up, GR_BLOOM_UP_FRAG, hdrFormat, true);
    make(s->composite, GR_COMPOSITE_FRAG, outputFormat);
}

// Writes a square image and its halvings.
template <typename T>
void writeMips(nvrhi::ICommandList* commands, nvrhi::ITexture* texture, std::vector<T> level, uint32_t side, size_t channels) {
    for (uint32_t mip = 0; side; mip++, side /= 2) {
        commands->writeTexture(texture, 0, mip, level.data(), size_t(side) * channels);
        const size_t half = side / 2;
        for (size_t y = 0; y < half; y++)
            for (size_t x = 0; x < half; x++)
                for (size_t c = 0; c < channels; c++) {
                    const size_t a = (y * 2 * side + x * 2) * channels + c, row = side * channels;
                    level[(y * half + x) * channels + c] = T((level[a] + level[a + channels] + level[a + row] + level[a + row + channels]) / 4);
                }
    }
}

// What the shader's noise() gives at p: the noise cube filtered between its cells.
float noiseAt(const gr_scene* s, float x, float y, float z) {
    const float p[3] = {x - 0.5f, y - 0.5f, z - 0.5f};
    int low[3];
    float part[3];
    for (int i = 0; i < 3; i++) low[i] = int(std::floor(p[i])), part[i] = p[i] - float(low[i]);
    float sum = 0;
    for (int k = 0; k < 8; k++) {
        float share = 1;
        size_t at[3];
        for (int i = 0; i < 3; i++) {
            const int high = k >> i & 1;
            at[i] = size_t((low[i] + high) & int(noiseSize - 1));
            share *= high ? part[i] : 1 - part[i];
        }
        sum += share * s->noiseValues[(at[2] * noiseSize + at[1]) * noiseSize + at[0]];
    }
    return sum / 255;
}

// Random values in a tiling cube; its mips are what smooths the patterns far away.
void createNoise(gr_scene* s) {
    uint32_t mips = 1;
    while (noiseSize >> mips) mips++;
    s->noise = s->device->createTexture(nvrhi::TextureDesc()
        .setDimension(nvrhi::TextureDimension::Texture3D)
        .setWidth(noiseSize).setHeight(noiseSize).setDepth(noiseSize)
        .setMipLevels(mips)
        .setFormat(nvrhi::Format::R8_UNORM)
        .setDebugName("noise")
        .enableAutomaticStateTracking(nvrhi::ResourceStates::ShaderResource));
    std::vector<uint8_t> level(noiseSize * noiseSize * noiseSize);
    uint32_t state = 0x9e3779b9;
    for (uint8_t& value : level) {
        state ^= state << 13, state ^= state >> 17, state ^= state << 5;
        value = uint8_t(state >> 24);
    }
    s->noiseValues = level;
    s->speckle = createImage(s->device, "speckle", noiseSize, noiseSize, mips, nvrhi::Format::R8_UNORM, false);
    s->commands->open();
    writeMips(s->commands, s->speckle, std::vector<uint8_t>(level.begin(), level.begin() + noiseSize * noiseSize), noiseSize, 1);
    for (uint32_t mip = 0, size = noiseSize; mip < mips; mip++, size /= 2) {
        s->commands->writeTexture(s->noise, 0, mip, level.data(), size, size_t(size) * size);
        std::vector<uint8_t> next(size_t(size / 2) * (size / 2) * (size / 2));
        const uint32_t half = size / 2;
        for (uint32_t i = 0; i < next.size(); i++) {
            const uint32_t x = i % half * 2, y = i / half % half * 2, z = i / half / half * 2;
            uint32_t sum = 4;
            for (int k = 0; k < 8; k++)
                sum += level[(size_t(z + (k >> 2)) * size + y + (k >> 1 & 1)) * size + x + (k & 1)];
            next[i] = uint8_t(sum / 8);
        }
        level = std::move(next);
    }
    s->commands->close();
    s->device->executeCommandList(s->commands);
}

// Halves a square RGBA image; colours are averaged as light, not as their sRGB bytes.
std::vector<uint8_t> half(const std::vector<uint8_t>& from, uint32_t size, bool srgb) {
    static const auto linear = [] {
        std::array<float, 256> table;
        for (int i = 0; i < 256; i++) {
            const float c = i / 255.0f;
            table[i] = c <= 0.04045f ? c / 12.92f : std::pow((c + 0.055f) / 1.055f, 2.4f);
        }
        return table;
    }();
    const uint32_t out = size / 2;
    std::vector<uint8_t> to(size_t(out) * out * 4);
    for (uint32_t y = 0; y < out; y++)
        for (uint32_t x = 0; x < out; x++)
            for (uint32_t c = 0; c < 4; c++) {
                const uint8_t* a = &from[(size_t(y) * 2 * size + x * 2) * 4 + c];
                const uint8_t four[4] = {a[0], a[4], a[size * 4], a[size * 4 + 4]};
                float sum = 0;
                for (uint8_t value : four) sum += srgb && c < 3 ? linear[value] : value / 255.0f;
                float mean = sum / 4;
                if (srgb && c < 3) mean = mean <= 0.0031308f ? mean * 12.92f : 1.055f * std::pow(mean, 1 / 2.4f) - 0.055f;
                to[(size_t(y) * out + x) * 4 + c] = uint8_t(std::lround(mean * 255));
            }
    return to;
}

// Colour maps, and normal maps with other figures packed in, as two mipmapped arrays of square layers.
template <typename Load>
void createMaterials(gr_scene* s, const char* name, uint32_t layers, nvrhi::TextureHandle& colors,
                     nvrhi::TextureHandle& details, Load load) {
    auto device = s->device;
    constexpr uint32_t size = 1024, mips = 11;
    auto array = [&](nvrhi::Format format) {
        return device->createTexture(nvrhi::TextureDesc()
            .setDimension(nvrhi::TextureDimension::Texture2DArray)
            .setWidth(size).setHeight(size).setArraySize(layers).setMipLevels(mips)
            .setFormat(format)
            .setDebugName(name)
            .enableAutomaticStateTracking(nvrhi::ResourceStates::ShaderResource));
    };
    colors = array(nvrhi::Format::SRGBA8_UNORM);
    details = array(nvrhi::Format::RGBA8_UNORM);
    s->commands->open();
    for (uint32_t layer = 0; layer < layers; layer++) {
        std::vector<uint8_t> color, detail;
        load(layer, size, color, detail);
        for (uint32_t mip = 0, side = size; mip < mips; mip++, side /= 2) {
            s->commands->writeTexture(colors, layer, mip, color.data(), size_t(side) * 4);
            s->commands->writeTexture(details, layer, mip, detail.data(), size_t(side) * 4);
            if (side == 1) break;
            color = half(color, side, true);
            detail = half(detail, side, false);
        }
    }
    s->commands->close();
    device->executeCommandList(s->commands);
    device->waitForIdle();
}

// The ground: normal and roughness. The tools: normal, roughness and metal, their shade in the colour.
void createSurfaceTextures(gr_scene* s) {
    const std::string assets = std::string(gr_app_resources()) + "/assets/";
    createMaterials(s, "land", uint32_t(std::size(landMaterials)), s->landColor, s->landDetail,
        [&](uint32_t layer, uint32_t size, std::vector<uint8_t>& color, std::vector<uint8_t>& detail) {
            const std::string base = assets + "terrain/" + landMaterials[layer] + "_";
            color = loadImage(base + "diff.jpg", size);
            detail = loadImage(base + "nor_gl.jpg", size);
            const std::vector<uint8_t> rough = loadImage(base + "rough.jpg", size);
            for (size_t i = 0; i < size_t(size) * size; i++) detail[i * 4 + 2] = rough[i * 4];
        });
    createMaterials(s, "tools", uint32_t(std::size(toolMaterials)), s->toolColor, s->toolDetail,
        [&](uint32_t layer, uint32_t size, std::vector<uint8_t>& color, std::vector<uint8_t>& detail) {
            const std::string base = assets + "tools/" + toolMaterials[layer] + "_";
            color = loadImage(base + "diff.jpg", size);
            detail = loadImage(base + "nor.jpg", size);
            const std::vector<uint8_t> arm = loadImage(base + "arm.jpg", size);
            for (size_t i = 0; i < size_t(size) * size; i++) {
                const uint32_t shade = 96 + arm[i * 4] * 159 / 255;
                for (int c = 0; c < 3; c++) color[i * 4 + c] = uint8_t(color[i * 4 + c] * shade / 255);
                detail[i * 4 + 2] = arm[i * 4 + 1];
                detail[i * 4 + 3] = arm[i * 4 + 2];
            }
        });
}

// The maps of the sky, clouds and far shadows, the passes that fill them, the BRDF table and the font.
void createEnvironment(gr_scene* s) {
    auto device = s->device;
    auto commands = s->commands;
    s->prefiltered = createImage(device, "prefiltered", prefilterWidth, prefilterHeight, prefilterMips,
                                 nvrhi::Format::RGBA16_FLOAT, true);
    s->lut = createImage(device, "brdf", 128, 128, 1, nvrhi::Format::RG16_FLOAT, true);
    for (int i = 0; i < 3; i++) {
        s->skyMaps[i] = createImage(device, "sky", skyWidth, skyHeight, skyMips, nvrhi::Format::RGBA16_FLOAT, true);
        s->cloudMaps[i] = createImage(device, "clouds", cloudWidth, cloudHeight, 1, nvrhi::Format::RGBA16_FLOAT, true);
        s->farMaps[i] = createTarget(device, "far shadow", farShadowSize, farShadowSize, depthFormat);
    }

    auto layout = [&](std::initializer_list<nvrhi::BindingLayoutItem> items) {
        auto desc = nvrhi::BindingLayoutDesc().setVisibility(nvrhi::ShaderType::Compute);
        for (const auto& item : items) desc.addItem(item);
        return device->createBindingLayout(desc);
    };
    using Item = nvrhi::BindingLayoutItem;
    auto skyLayout = layout({Item::Texture_UAV(0), Item::PushConstants(0, sizeof(SkyPush))});
    auto filterLayout = layout({Item::Texture_SRV(0), Item::Sampler(0), Item::Texture_UAV(0), Item::PushConstants(0, sizeof(float))});
    auto cloudLayout = layout({Item::Texture_SRV(0), Item::Sampler(0), Item::Texture_UAV(0), Item::PushConstants(0, sizeof(CloudPush))});
    auto lutLayout = layout({Item::Texture_UAV(0)});
    auto pipeline = [&](int shader, nvrhi::IBindingLayout* binding) {
        auto made = device->createComputePipeline(nvrhi::ComputePipelineDesc()
            .setComputeShader(s->shaders[shader]).addBindingLayout(binding));
        if (!made) throw std::runtime_error("cannot create a compute pipeline");
        return made;
    };
    s->skyFill = pipeline(GR_SKY_COMP, skyLayout);
    s->filter = pipeline(GR_PREFILTER_COMP, filterLayout);
    s->cloudFill = pipeline(GR_CLOUDS_COMP, cloudLayout);
    auto integrate = pipeline(GR_BRDF_COMP, lutLayout);

    auto uav = [&](nvrhi::ITexture* texture, uint32_t mip) {
        return nvrhi::BindingSetItem::Texture_UAV(0, texture, nvrhi::Format::UNKNOWN, nvrhi::TextureSubresourceSet(mip, 1, 0, 1));
    };
    for (int i = 0; i < 3; i++) {
        for (uint32_t mip = 0; mip < skyMips; mip++)
            s->skyWrites[i][mip] = device->createBindingSet(nvrhi::BindingSetDesc()
                .addItem(uav(s->skyMaps[i], mip))
                .addItem(nvrhi::BindingSetItem::PushConstants(0, sizeof(SkyPush))), skyLayout);
        for (uint32_t mip = 0; mip < prefilterMips; mip++)
            s->filters[i][mip] = device->createBindingSet(nvrhi::BindingSetDesc()
                .addItem(nvrhi::BindingSetItem::Texture_SRV(0, s->skyMaps[i]))
                .addItem(nvrhi::BindingSetItem::Sampler(0, s->linear))
                .addItem(uav(s->prefiltered, mip))
                .addItem(nvrhi::BindingSetItem::PushConstants(0, sizeof(float))), filterLayout);
        s->cloudWrites[i] = device->createBindingSet(nvrhi::BindingSetDesc()
            .addItem(nvrhi::BindingSetItem::Texture_SRV(0, s->noise))
            .addItem(nvrhi::BindingSetItem::Sampler(0, s->tiled))
            .addItem(uav(s->cloudMaps[i], 0))
            .addItem(nvrhi::BindingSetItem::PushConstants(0, sizeof(CloudPush))), cloudLayout);
    }

    commands->open();
    auto set = device->createBindingSet(nvrhi::BindingSetDesc()
        .addItem(nvrhi::BindingSetItem::Texture_UAV(0, s->lut)), lutLayout);
    commands->setComputeState(nvrhi::ComputeState().setPipeline(integrate).addBindingSet(set));
    commands->dispatch(16, 16);

    const FontAtlas atlas = rasterizeFont();
    s->font = createImage(device, "font", FontAtlas::width, FontAtlas::height, uint32_t(atlas.levels.size()),
                          nvrhi::Format::R8_UNORM, false);
    for (uint32_t level = 0; level < atlas.levels.size(); level++)
        commands->writeTexture(s->font, 0, level, atlas.levels[level].data(), FontAtlas::width >> level);
    commands->close();
    device->executeCommandList(commands);
    device->waitForIdle();
}

void createGrid(gr_scene* s) {
    s->gridBuffer = createBuffer(s->device, "grid", 16, 0, nvrhi::ResourceStates::ConstantBuffer);
    const std::vector<uint8_t> none(size_t(gridX) * gridY * gridZ * 4);
    s->commands->open();
    for (int i = 0; i < 3; i++) {
        s->grid[i] = s->device->createTexture(nvrhi::TextureDesc()
            .setDimension(nvrhi::TextureDimension::Texture3D)
            .setWidth(gridX).setHeight(gridY).setDepth(gridZ)
            .setFormat(gridBytes[i] == 2 ? nvrhi::Format::RG8_UNORM : nvrhi::Format::RGBA8_UNORM)
            .setDebugName("light grid")
            .enableAutomaticStateTracking(nvrhi::ResourceStates::ShaderResource));
        s->commands->writeTexture(s->grid[i], 0, 0, none.data(), gridX * gridBytes[i], size_t(gridX) * gridY * gridBytes[i]);
    }
    s->commands->close();
    s->device->executeCommandList(s->commands);
}

void createResources(gr_scene* s) {
    auto device = s->device;
    s->linear = device->createSampler(nvrhi::SamplerDesc()
        .setAllFilters(true)
        .setAddressU(nvrhi::SamplerAddressMode::Wrap)
        .setAddressV(nvrhi::SamplerAddressMode::Clamp));
    s->tiled = device->createSampler(nvrhi::SamplerDesc().setAllFilters(true)
        .setAllAddressModes(nvrhi::SamplerAddressMode::Wrap));
    s->clamped = device->createSampler(nvrhi::SamplerDesc().setAllFilters(true)
        .setAllAddressModes(nvrhi::SamplerAddressMode::Clamp));
    s->nearest = device->createSampler(nvrhi::SamplerDesc().setAllFilters(false)
        .setAllAddressModes(nvrhi::SamplerAddressMode::Clamp));
    s->comparison = device->createSampler(nvrhi::SamplerDesc().setAllFilters(true)
        .setAllAddressModes(nvrhi::SamplerAddressMode::Clamp)
        .setReductionType(nvrhi::SamplerReductionType::Comparison));

    using State = nvrhi::ResourceStates;
    for (int i = 0; i < maxEyes; i++)
        s->frameBuffers[i] = createBuffer(device, "frame", sizeof(FrameConstants), 0, State::ConstantBuffer);
    s->vertexBuffer = createBuffer(device, "vertices", uint64_t(maxVertices) * 32, 4, State::ShaderResource);
    s->indexBuffer = createBuffer(device, "indices", uint64_t(maxIndices) * 4, 4, State::IndexBuffer);
    s->instanceBuffer = createBuffer(device, "instances", uint64_t(maxInstances) * instanceSize, instanceSize,
                                     State::ShaderResource);
    s->quadBuffer = createBuffer(device, "quads", maxQuads * sizeof(gr_quad), sizeof(gr_quad), State::ShaderResource);
    s->paintBuffer = createBuffer(device, "paint", uint64_t(maxPaint) * 4, 4, State::ShaderResource);
    s->shadowMap = createTarget(device, "shadow", 2 * shadowSize, shadowSize, depthFormat);
    s->landBuffer = createBuffer(device, "land", uint64_t(landSamples) * landSampleSize, landSampleSize,
                                 State::ShaderResource);
    s->anisotropic = device->createSampler(nvrhi::SamplerDesc().setAllFilters(true).setMaxAnisotropy(4)
        .setAllAddressModes(nvrhi::SamplerAddressMode::Wrap));

    s->casterBuffer = createBuffer(device, "casters", uint64_t(maxCasters) * instanceSize, instanceSize,
                                   State::ShaderResource);
    createNoise(s);
    createEnvironment(s);
    createSurfaceTextures(s);
    auto foliage = [&](nvrhi::Format format) {
        return device->createTexture(nvrhi::TextureDesc()
            .setDimension(nvrhi::TextureDimension::Texture2DArray)
            .setWidth(foliageSide).setHeight(foliageSide).setArraySize(foliageLayers).setMipLevels(foliageMips)
            .setFormat(format)
            .setDebugName("foliage")
            .enableAutomaticStateTracking(State::ShaderResource));
    };
    s->foliageColor = foliage(nvrhi::Format::SRGBA8_UNORM);
    s->foliageDetail = foliage(nvrhi::Format::RGBA8_UNORM);
    createGrid(s);
    s->landMap = device->createTexture(nvrhi::TextureDesc()
        .setWidth(landSide).setHeight(landSide).setMipLevels(10)
        .setFormat(nvrhi::Format::RGBA8_SNORM)
        .setDebugName("land map")
        .enableAutomaticStateTracking(nvrhi::ResourceStates::ShaderResource));
    s->landNoise = createImage(device, "land noise", landSide, landSide, 10, nvrhi::Format::RGBA8_UNORM, false);

    s->farFrame = createBuffer(device, "far frame", sizeof(FrameConstants), 0, State::ConstantBuffer);
    auto sceneSet = [&](nvrhi::IBuffer* frame, nvrhi::IBuffer* instances, nvrhi::ITexture* farA, nvrhi::ITexture* farB) {
        auto desc = nvrhi::BindingSetDesc()
            .addItem(nvrhi::BindingSetItem::ConstantBuffer(1, frame))
            .addItem(nvrhi::BindingSetItem::StructuredBuffer_SRV(0, s->vertexBuffer))
            .addItem(nvrhi::BindingSetItem::StructuredBuffer_SRV(1, instances))
            .addItem(nvrhi::BindingSetItem::StructuredBuffer_SRV(5, s->quadBuffer))
            .addItem(nvrhi::BindingSetItem::StructuredBuffer_SRV(9, s->paintBuffer))
            .addItem(nvrhi::BindingSetItem::StructuredBuffer_SRV(12, s->landBuffer))
            .addItem(nvrhi::BindingSetItem::ConstantBuffer(30, s->gridBuffer))
            .addItem(nvrhi::BindingSetItem::PushConstants(0, pushSize));
        const std::pair<uint32_t, nvrhi::ITexture*> textures[] = {
            {2, s->shadowMap}, {3, s->prefiltered}, {4, s->lut}, {6, s->font}, {8, s->noise}, {10, s->landColor},
            {11, s->landDetail}, {13, s->landMap}, {14, s->landNoise}, {15, s->speckle}, {16, s->toolColor},
            {17, s->toolDetail}, {18, farA}, {19, farB},
            {30, s->grid[0]}, {31, s->grid[1]}, {32, s->grid[2]}, {20, s->foliageColor}, {21, s->foliageDetail}};
        for (auto [slot, texture] : textures) desc.addItem(nvrhi::BindingSetItem::Texture_SRV(slot, texture));
        nvrhi::ISampler* samplers[] = {s->linear, s->comparison, s->tiled, s->anisotropic, s->clamped};
        for (uint32_t slot = 0; slot < 5; slot++) desc.addItem(nvrhi::BindingSetItem::Sampler(slot, samplers[slot]));
        return device->createBindingSet(desc, s->sceneLayout);
    };
    // what draws into a far map must not have them bound
    s->casterSet = sceneSet(s->farFrame, s->casterBuffer, s->shadowMap, s->shadowMap);
    for (int eye = 0; eye < maxEyes; eye++)
        for (int i = 0; i < 3; i++) {
            s->sceneSets[eye][i] = sceneSet(s->frameBuffers[eye], s->instanceBuffer, s->farMaps[i], s->farMaps[(i + 1) % 3]);
            for (int k = 0; k < 3; k++)
                s->skySets[eye][i][k] = device->createBindingSet(nvrhi::BindingSetDesc()
                    .addItem(nvrhi::BindingSetItem::ConstantBuffer(1, s->frameBuffers[eye]))
                    .addItem(nvrhi::BindingSetItem::Sampler(0, s->linear))
                    .addItem(nvrhi::BindingSetItem::Sampler(2, s->tiled))
                    .addItem(nvrhi::BindingSetItem::Texture_SRV(7, s->skyMaps[i]))
                    .addItem(nvrhi::BindingSetItem::Texture_SRV(8, s->noise))
                    .addItem(nvrhi::BindingSetItem::Texture_SRV(19, s->skyMaps[(i + 1) % 3]))
                    .addItem(nvrhi::BindingSetItem::Texture_SRV(20, s->cloudMaps[k]))
                    .addItem(nvrhi::BindingSetItem::Texture_SRV(21, s->cloudMaps[(k + 1) % 3])), s->skyLayout);
        }
}

Screen* screenFor(gr_scene* s, uint32_t width, uint32_t height, uint32_t samples, uint32_t eye) {
    for (auto& screen : s->screens)
        if (screen->width == width && screen->height == height && screen->samples == samples && screen->eye == eye)
            return screen.get();
    if (s->screens.size() >= 6) { // resized window or cycled MSAA modes
        s->device->waitForIdle();
        s->screens.erase(s->screens.begin());
    }
    auto device = s->device;
    auto owned = std::make_unique<Screen>();
    Screen& screen = *owned;
    screen.width = width;
    screen.height = height;
    screen.samples = samples;
    screen.eye = eye;
    if (samples > 1) {
        screen.msaaColor = createTarget(device, "msaa color", width, height, hdrFormat, samples);
        screen.msaaDepth = createTarget(device, "msaa depth", width, height, depthFormat, samples);
    }
    screen.color = createTarget(device, "color", width, height, hdrFormat);
    screen.depth = createTarget(device, "depth", width, height, depthFormat);
    const uint32_t halfWidth = std::max(width / 2, 1u), halfHeight = std::max(height / 2, 1u);
    screen.ao = createTarget(device, "ao", halfWidth, halfHeight, nvrhi::Format::R8_UNORM);
    screen.aoBlurred = createTarget(device, "ao blurred", halfWidth, halfHeight, nvrhi::Format::R8_UNORM);
    for (int i = 0; i < bloomLevels; i++)
        screen.bloom[i] = createTarget(device, "bloom", std::max(width >> (i + 2), 1u), std::max(height >> (i + 2), 1u),
                                       hdrFormat);

    auto set = [&](nvrhi::ITexture* a, nvrhi::ITexture* b, nvrhi::ITexture* c, nvrhi::ISampler* sampler) {
        return device->createBindingSet(nvrhi::BindingSetDesc()
            .addItem(nvrhi::BindingSetItem::ConstantBuffer(1, s->frameBuffers[eye]))
            .addItem(nvrhi::BindingSetItem::Texture_SRV(0, a))
            .addItem(nvrhi::BindingSetItem::Texture_SRV(1, b))
            .addItem(nvrhi::BindingSetItem::Texture_SRV(2, c))
            .addItem(nvrhi::BindingSetItem::Texture_SRV(3, screen.depth))
            .addItem(nvrhi::BindingSetItem::Sampler(0, sampler))
            .addItem(nvrhi::BindingSetItem::PushConstants(0, postPushSize)), s->postLayout);
    };
    screen.ssao = set(screen.depth, screen.depth, screen.depth, s->nearest);
    screen.blur = set(screen.ao, screen.depth, screen.depth, s->nearest);
    for (int i = 0; i < bloomLevels; i++) {
        nvrhi::ITexture* from = i == 0 ? screen.color.Get() : screen.bloom[i - 1].Get();
        screen.down[i] = set(from, from, from, s->clamped);
        screen.up[i] = set(screen.bloom[i], screen.bloom[i], screen.bloom[i], s->clamped);
    }
    screen.composite = set(screen.color, screen.bloom[0], screen.aoBlurred, s->clamped);
    s->screens.push_back(std::move(owned));
    return &screen;
}

vk::CommandBuffer nativeCommands(gr_scene* s) {
    return VkCommandBuffer(s->commands->getNativeObject(nvrhi::ObjectTypes::VK_CommandBuffer));
}

void transition(gr_scene* s, std::initializer_list<std::pair<nvrhi::ITexture*, nvrhi::ResourceStates>> textures) {
    for (auto [texture, state] : textures) s->commands->setTextureState(texture, nvrhi::AllSubresources, state);
    s->commands->commitBarriers();
}

// Orders attachment writes/resolves and buffer/texture uploads before the next pass without stalling unrelated stages.
void passBarrier(vk::CommandBuffer commands, bool postOnly = false) {
    auto barrier = vk::MemoryBarrier2()
        .setSrcStageMask(postOnly
            ? (vk::PipelineStageFlagBits2::eColorAttachmentOutput | vk::PipelineStageFlagBits2::eEarlyFragmentTests |
               vk::PipelineStageFlagBits2::eLateFragmentTests)
            : (vk::PipelineStageFlagBits2::eColorAttachmentOutput | vk::PipelineStageFlagBits2::eEarlyFragmentTests |
               vk::PipelineStageFlagBits2::eLateFragmentTests |
               vk::PipelineStageFlagBits2::eCopy | vk::PipelineStageFlagBits2::eTransfer))
        .setSrcAccessMask(postOnly
            ? (vk::AccessFlagBits2::eColorAttachmentWrite | vk::AccessFlagBits2::eDepthStencilAttachmentWrite)
            : (vk::AccessFlagBits2::eColorAttachmentWrite | vk::AccessFlagBits2::eDepthStencilAttachmentWrite |
               vk::AccessFlagBits2::eTransferWrite))
        .setDstStageMask(postOnly
            ? (vk::PipelineStageFlagBits2::eFragmentShader | vk::PipelineStageFlagBits2::eColorAttachmentOutput)
            : (vk::PipelineStageFlagBits2::eVertexInput | vk::PipelineStageFlagBits2::eVertexShader |
               vk::PipelineStageFlagBits2::eEarlyFragmentTests | vk::PipelineStageFlagBits2::eFragmentShader |
               vk::PipelineStageFlagBits2::eColorAttachmentOutput | vk::PipelineStageFlagBits2::eLateFragmentTests))
        .setDstAccessMask(postOnly
            ? (vk::AccessFlagBits2::eShaderSampledRead | vk::AccessFlagBits2::eColorAttachmentRead |
               vk::AccessFlagBits2::eColorAttachmentWrite)
            : (vk::AccessFlagBits2::eIndexRead | vk::AccessFlagBits2::eShaderRead |
               vk::AccessFlagBits2::eColorAttachmentRead | vk::AccessFlagBits2::eColorAttachmentWrite |
               vk::AccessFlagBits2::eDepthStencilAttachmentRead | vk::AccessFlagBits2::eDepthStencilAttachmentWrite));
    commands.pipelineBarrier2(vk::DependencyInfo().setMemoryBarriers(barrier));
}

void beginPass(vk::CommandBuffer commands, uint32_t width, uint32_t height,
               const vk::RenderingAttachmentInfo* color, const vk::RenderingAttachmentInfo* depth,
               bool postOnly = false, uint32_t top = 0, uint32_t rows = 0) {
    passBarrier(commands, postOnly);
    const auto area = vk::Rect2D({0, int32_t(top)}, {width, rows ? rows : height});
    auto info = vk::RenderingInfo().setRenderArea(area).setLayerCount(1);
    if (color) info.setColorAttachments(*color);
    if (depth) info.setPDepthAttachment(depth);
    commands.beginRendering(info);
    // Y up in clip space, as NVRHI does it.
    commands.setViewport(0, vk::Viewport(0, float(height), float(width), -float(height), 0, 1));
    commands.setScissor(0, area);
}

void bind(vk::CommandBuffer commands, const Pipeline& pipeline, nvrhi::IBindingSet* set) {
    commands.bindPipeline(vk::PipelineBindPoint::eGraphics, pipeline.pipeline);
    commands.bindDescriptorSets(vk::PipelineBindPoint::eGraphics, pipeline.layout, 0, descriptorSet(set), {});
}

template <typename T>
void push(vk::CommandBuffer commands, const Pipeline& pipeline, const T& value) {
    commands.pushConstants(pipeline.layout, vk::ShaderStageFlagBits::eAll, 0, sizeof(T), &value);
}

void drawBatches(gr_scene* s, vk::CommandBuffer commands, const Pipeline& pipeline, nvrhi::IBindingSet* set,
                 const std::vector<gr_batch>& batches,
                 size_t from, size_t to) {
    if (from >= to) return;
    bind(commands, pipeline, set);
    commands.bindIndexBuffer(nativeBuffer(s->indexBuffer), 0, vk::IndexType::eUint32);
    for (size_t i = from; i < to; i++) {
        const gr_batch& batch = batches[i];
        const Mesh& mesh = s->meshes[batch.mesh];
        push(commands, pipeline, mesh.flags);
        commands.drawIndexed(mesh.indexCount, batch.count, mesh.firstIndex, mesh.vertexOffset, batch.first);
    }
}

const Pipeline& shadowPipeline(const gr_scene* s, uint32_t flags) {
    return flags & leavesMesh ? s->leafShadow : flags & woodMesh ? s->woodShadow : s->shadow;
}

void drawShadows(gr_scene* s, vk::CommandBuffer commands, const std::vector<gr_batch>& batches, size_t end) {
    nvrhi::IBindingSet* set = s->sceneSets[0][s->turn];
    for (size_t i = 0, from = 0; i < end; i++) {
        const Pipeline& pipeline = shadowPipeline(s, s->meshes[batches[i].mesh].flags);
        if (i + 1 < end && &pipeline == &shadowPipeline(s, s->meshes[batches[i + 1].mesh].flags)) continue;
        drawBatches(s, commands, pipeline, set, batches, from, i + 1);
        from = i + 1;
    }
}

// The land's patches, the parts, the textured tools and the plants, each with its own pipeline.
void drawOpaque(gr_scene* s, vk::CommandBuffer commands, const MainPipelines& mp, nvrhi::IBindingSet* set,
                size_t begin, size_t end) {
    const Pipeline* parts = s->paint ? &mp.painted : &mp.solid;
    auto pipelineOf = [&](const gr_batch& batch) -> const Pipeline* {
        const uint32_t flags = s->meshes[batch.mesh].flags;
        if (flags & meadowMesh) return flags & leavesMesh ? &mp.meadowCards : &mp.meadow;
        if (flags & leavesMesh) return &mp.leaves;
        if (flags & woodMesh) return &mp.wood;
        return flags & drapedMesh ? &mp.ground : flags & texturedMesh ? &mp.textured : parts;
    };
    for (size_t i = begin, from = begin; i < end; i++) {
        const Pipeline* pipeline = pipelineOf(s->batches[i]);
        if (i + 1 < end && pipeline == pipelineOf(s->batches[i + 1])) continue;
        drawBatches(s, commands, *pipeline, set, s->batches, from, i + 1);
        from = i + 1;
    }
}

// `mask` writes only depth, so that SSAO leaves the boards alone.
void drawBoards(gr_scene* s, vk::CommandBuffer commands, const MainPipelines& mp, nvrhi::IBindingSet* set, bool mask,
                bool world) {
    auto draw = [&](const gr_board& board, const Pipeline& pipeline) {
        bind(commands, pipeline, set);
        BoardPush constants{{}, {board.size[0], board.size[1]}, board.first, 0};
        memcpy(constants.model, board.model, sizeof(constants.model));
        push(commands, pipeline, constants);
        commands.draw(6, board.count, 0, 0);
    };
    for (const gr_board& board : s->boards) {
        if ((board.depth == GR_BOARD_WORLD) != world) continue;
        if (mask) {
            draw(board, mp.mask);
            continue;
        }
        const bool top = board.depth == GR_BOARD_TOP;
        draw(board, top ? mp.overlayCap : mp.glassCap);
        draw(board, top ? mp.overlay : mp.glass);
    }
}

void fullscreen(gr_scene* s, nvrhi::ITexture* target, const Pipeline& pipeline, nvrhi::IBindingSet* set,
                const float (&constants)[4], bool keep = false, nvrhi::Format format = nvrhi::Format::UNKNOWN) {
    const auto& desc = target->getDesc();
    transition(s, {{target, nvrhi::ResourceStates::RenderTarget}});
    const auto commands = nativeCommands(s);
    auto color = vk::RenderingAttachmentInfo()
        .setImageView(imageView(target, format))
        .setImageLayout(vk::ImageLayout::eColorAttachmentOptimal)
        .setLoadOp(keep ? vk::AttachmentLoadOp::eLoad : vk::AttachmentLoadOp::eDontCare)
        .setStoreOp(vk::AttachmentStoreOp::eStore);
    beginPass(commands, desc.width, desc.height, &color, nullptr, true);
    bind(commands, pipeline, set);
    push(commands, pipeline, constants);
    commands.draw(3, 1, 0, 0);
    commands.endRendering();
}

void mainPass(gr_scene* s, Screen& screen, const MainPipelines& mp, nvrhi::IBindingSet* set,
              nvrhi::IBindingSet* sky) {
    using State = nvrhi::ResourceStates;
    const bool msaa = screen.samples > 1;
    if (msaa) {
        transition(s, {{screen.color, State::RenderTarget}, {screen.depth, State::DepthWrite},
                       {screen.msaaColor, State::RenderTarget}, {screen.msaaDepth, State::DepthWrite},
                       {s->shadowMap, sampledDepth}});
    } else {
        transition(s, {{screen.color, State::RenderTarget}, {screen.depth, State::DepthWrite},
                       {s->shadowMap, sampledDepth}});
    }
    const auto commands = nativeCommands(s);
    auto color = vk::RenderingAttachmentInfo()
        .setImageView(imageView(msaa ? screen.msaaColor : screen.color))
        .setImageLayout(vk::ImageLayout::eColorAttachmentOptimal)
        .setLoadOp(vk::AttachmentLoadOp::eClear)
        .setStoreOp(msaa ? vk::AttachmentStoreOp::eDontCare : vk::AttachmentStoreOp::eStore);
    if (msaa) {
        color.setResolveMode(vk::ResolveModeFlagBits::eAverage)
            .setResolveImageView(imageView(screen.color))
            .setResolveImageLayout(vk::ImageLayout::eColorAttachmentOptimal);
    }
    auto depth = vk::RenderingAttachmentInfo()
        .setImageView(imageView(msaa ? screen.msaaDepth : screen.depth))
        .setImageLayout(vk::ImageLayout::eDepthStencilAttachmentOptimal)
        .setLoadOp(vk::AttachmentLoadOp::eClear)
        .setStoreOp(msaa ? vk::AttachmentStoreOp::eDontCare : vk::AttachmentStoreOp::eStore)
        .setClearValue(vk::ClearDepthStencilValue(0.0f));
    if (msaa) {
        depth.setResolveMode(vk::ResolveModeFlagBits::eSampleZero)
            .setResolveImageView(imageView(screen.depth))
            .setResolveImageLayout(vk::ImageLayout::eDepthStencilAttachmentOptimal);
    }
    beginPass(commands, screen.width, screen.height, &color, &depth);

    drawOpaque(s, commands, mp, set, 0, s->opaqueBatches);
    bind(commands, mp.sky, sky);
    commands.draw(3, 1, 0, 0);
    drawBatches(s, commands, mp.blended, set, s->batches, s->opaqueBatches, s->placedBatch);
    drawOpaque(s, commands, mp, set, s->placedBatch, s->panelBatch);
    drawBoards(s, commands, mp, set, false, true);
    // the UI: its depth range puts it before the whole world, and keeps its own order within
    commands.setViewport(0, vk::Viewport(0, float(screen.height), float(screen.width), -float(screen.height), uiDepth, 1));
    drawOpaque(s, commands, mp, set, s->panelBatch, s->pointerBatch);
    drawBoards(s, commands, mp, set, false, false);
    drawOpaque(s, commands, mp, set, s->pointerBatch, s->batches.size());
    drawBoards(s, commands, mp, set, true, false);
    // at their own depth, so that what is in front of them keeps its shading
    commands.setViewport(0, vk::Viewport(0, float(screen.height), float(screen.width), -float(screen.height), 0, 1));
    drawBoards(s, commands, mp, set, true, true);
    commands.endRendering();
    passBarrier(commands, true);
    transition(s, {{screen.color, State::ShaderResource}, {screen.depth, sampledDepth}});
}

void occlusion(gr_scene* s, Screen& screen) {
    const float none[4] = {};
    fullscreen(s, screen.ao, s->ssao, screen.ssao, none);
    transition(s, {{screen.ao, nvrhi::ResourceStates::ShaderResource}});
    fullscreen(s, screen.aoBlurred, s->blur, screen.blur, none);
    transition(s, {{screen.aoBlurred, nvrhi::ResourceStates::ShaderResource}});
}

void glow(gr_scene* s, Screen& screen) {
    auto constants = [](nvrhi::ITexture* source, float threshold, float (&out)[4]) {
        out[0] = 1.0f / source->getDesc().width;
        out[1] = 1.0f / source->getDesc().height;
        out[2] = threshold;
        out[3] = 0;
    };
    float values[4];
    for (int i = 0; i < bloomLevels; i++) {
        nvrhi::ITexture* source = i == 0 ? screen.color.Get() : screen.bloom[i - 1].Get();
        constants(source, i == 0 ? 2.5f / s->exposure : 0, values);
        fullscreen(s, screen.bloom[i], s->down, screen.down[i], values);
        transition(s, {{screen.bloom[i], nvrhi::ResourceStates::ShaderResource}});
    }
    for (int i = bloomLevels - 1; i > 0; i--) {
        constants(screen.bloom[i], 0, values);
        fullscreen(s, screen.bloom[i - 1], s->up, screen.up[i], values, true);
        transition(s, {{screen.bloom[i - 1], nvrhi::ResourceStates::ShaderResource}});
    }
}

// The middle square around the focus as the sun sees it, and where the near one lies in it.
// Both move in whole texels so that edges do not crawl.
void lightMatrix(const float sun[3], const float focus[3], float (&out)[16], float (&shift)[2]) {
    const float z[3] = {sun[0], sun[1], sun[2]};
    const bool steep = std::fabs(z[1]) > 0.99f;
    const float hint[3] = {steep ? 1.0f : 0.0f, steep ? 0.0f : 1.0f, 0};
    float x[3] = {hint[1] * z[2] - hint[2] * z[1], hint[2] * z[0] - hint[0] * z[2], hint[0] * z[1] - hint[1] * z[0]};
    const float length = std::sqrt(x[0] * x[0] + x[1] * x[1] + x[2] * x[2]);
    for (float& value : x) value /= length;
    const float y[3] = {z[1] * x[2] - z[2] * x[1], z[2] * x[0] - z[0] * x[2], z[0] * x[1] - z[1] * x[0]};
    auto dot = [&](const float* a) { return a[0] * focus[0] + a[1] * focus[1] + a[2] * focus[2]; };
    constexpr float extent = shadowExtent * shadowSpan;
    auto snapped = [&](const float* axis, float half) {
        const float texel = 2 * half / shadowSize;
        return std::round(dot(axis) / texel) * texel;
    };
    const float cx = snapped(x, extent), cy = snapped(y, extent);
    shift[0] = (cx - snapped(x, shadowExtent)) / shadowExtent;
    shift[1] = (cy - snapped(y, shadowExtent)) / shadowExtent;
    for (int i = 0; i < 3; i++) {
        out[i * 4 + 0] = x[i] / extent;
        out[i * 4 + 1] = y[i] / extent;
        out[i * 4 + 2] = -z[i] / shadowDepth;
        out[i * 4 + 3] = 0;
    }
    out[12] = -cx / extent;
    out[13] = -cy / extent;
    out[14] = 0.5f + dot(z) / shadowDepth;
    out[15] = 1;
}

// Fits the far shadow map along `toward` over the whole land and what stands on it.
void farMatrix(const gr_scene* s, const float toward[3], float (&out)[16]) {
    float z[3] = {toward[0], std::max(toward[1], 0.05f), toward[2]};
    const float length = std::hypot(z[0], z[1], z[2]);
    for (float& value : z) value /= length;
    const float flat = std::max(std::hypot(z[0], z[2]), 1e-4f);
    const float x[3] = {z[2] / flat, 0, -z[0] / flat};
    const float y[3] = {z[1] * x[2] - z[2] * x[1], z[2] * x[0] - z[0] * x[2], z[0] * x[1] - z[1] * x[0]};
    const float* axes[3] = {x, y, z};
    const float low = s->lowest - 1, high = s->highest + 10, half = landSide / 2;
    float centre[3], reach[3];
    for (int k = 0; k < 3; k++) {
        const float* a = axes[k];
        centre[k] = a[1] * (low + high) / 2;
        reach[k] = std::fabs(a[0]) * half + std::fabs(a[1]) * (high - low) / 2 + std::fabs(a[2]) * half;
    }
    for (int i = 0; i < 3; i++) {
        out[i * 4 + 0] = x[i] / reach[0];
        out[i * 4 + 1] = y[i] / reach[1];
        out[i * 4 + 2] = -z[i] / (2 * reach[2]);
        out[i * 4 + 3] = 0;
    }
    out[12] = -centre[0] / reach[0];
    out[13] = -centre[1] / reach[1];
    out[14] = 0.5f + centre[2] / (2 * reach[2]);
    out[15] = 1;
}

// One strip of a far map, or all of it: only the casters that reach into it are drawn.
void farShadow(gr_scene* s, int slot, uint32_t strip, uint32_t strips) {
    nvrhi::ITexture* map = s->farMaps[slot];
    const float (&m)[16] = s->slots[slot].proj;
    memcpy(s->constants.light_proj, m, sizeof(m));
    s->commands->writeBuffer(s->farFrame, &s->constants, sizeof(s->constants));
    s->commands->setBufferState(s->farFrame, nvrhi::ResourceStates::ConstantBuffer);
    transition(s, {{map, nvrhi::ResourceStates::DepthWrite}});
    const auto commands = nativeCommands(s);
    auto depth = vk::RenderingAttachmentInfo()
        .setImageView(imageView(map))
        .setImageLayout(vk::ImageLayout::eDepthStencilAttachmentOptimal)
        .setLoadOp(vk::AttachmentLoadOp::eClear)
        .setStoreOp(vk::AttachmentStoreOp::eStore)
        .setClearValue(vk::ClearDepthStencilValue(1.0f));
    const uint32_t rows = farShadowSize / strips, top = strip * rows;
    beginPass(commands, farShadowSize, farShadowSize, nullptr, &depth, false, top, rows);
    commands.bindIndexBuffer(nativeBuffer(s->indexBuffer), 0, vk::IndexType::eUint32);
    const float above = 1 - 2 * float(top) / farShadowSize, below = 1 - 2 * float(top + rows) / farShadowSize;
    auto reaches = [&](const Caster& c) {
        const float at = m[1] * c.centre[0] + m[5] * c.centre[1] + m[9] * c.centre[2] + m[13];
        const float half = std::fabs(m[1]) * c.half[0] + std::fabs(m[5]) * c.half[1] + std::fabs(m[9]) * c.half[2];
        return at + half >= below && at - half <= above;
    };
    for (const gr_batch& batch : s->casterBatches) {
        const Mesh& mesh = s->meshes[batch.mesh];
        const Pipeline& pipeline = shadowPipeline(s, mesh.flags);
        bind(commands, pipeline, s->casterSet);
        push(commands, pipeline, mesh.flags);
        const uint32_t end = batch.first + batch.count;
        for (uint32_t i = batch.first, from = batch.first; i <= end; i++) {
            if (i < end && reaches(s->casters[i])) continue;
            if (i > from) commands.drawIndexed(mesh.indexCount, i - from, mesh.firstIndex, mesh.vertexOffset, from);
            from = i + 1;
        }
    }
    commands.endRendering();
    transition(s, {{map, sampledDepth}});
}

void startSlot(gr_scene* s, int slot, const sky::State& state) {
    Slot& made = s->slots[slot];
    memcpy(made.sun, state.sun, sizeof(made.sun));
    made.ambient = sky::ambient(state);
    farMatrix(s, state.light, made.proj);
    SkyPush values{{state.sun[0], state.sun[1], state.sun[2], state.night},
                   {made.ambient.ground[0], made.ambient.ground[1], made.ambient.ground[2], 0}};
    for (uint32_t mip = 0; mip < skyMips; mip++) {
        s->commands->setComputeState(nvrhi::ComputeState().setPipeline(s->skyFill).addBindingSet(s->skyWrites[slot][mip]));
        s->commands->setPushConstants(&values, sizeof(values));
        s->commands->dispatch((skyWidth >> mip) / 8, (skyHeight >> mip) / 8);
    }
}

void filterSky(gr_scene* s, int slot, uint32_t mip) {
    s->commands->setComputeState(nvrhi::ComputeState().setPipeline(s->filter).addBindingSet(s->filters[slot][mip]));
    const float roughness = float(mip) / (prefilterMips - 1);
    s->commands->setPushConstants(&roughness, sizeof(roughness));
    s->commands->dispatch((std::max(prefilterWidth >> mip, 1u) + 7) / 8, (std::max(prefilterHeight >> mip, 1u) + 7) / 8);
}

// Fixes the light and wind of the next cloud map, so that its tiles agree.
void startClouds(gr_scene* s, const sky::State& state, float time) {
    const sky::Ambient& a = s->slots[(s->turn + 1) % 3].ambient;
    CloudPush& c = s->cloudPush;
    for (int i = 0; i < 3; i++) {
        c.light[i] = state.light[i];
        c.color[i] = state.irradiance[i];
        c.ambient[i] = 0.5f * (a.zenith[i] + a.haze[i]);
        c.haze[i] = a.haze[i];
    }
    c.light[3] = 0.008f * time;
}

void clouds(gr_scene* s, int slot, uint32_t x, uint32_t y, uint32_t width, uint32_t height) {
    s->cloudPush.tile[0] = int32_t(x);
    s->cloudPush.tile[1] = int32_t(y);
    s->commands->setComputeState(nvrhi::ComputeState().setPipeline(s->cloudFill).addBindingSet(s->cloudWrites[slot]));
    s->commands->setPushConstants(&s->cloudPush, sizeof(s->cloudPush));
    s->commands->dispatch(width / 8, height / 8);
}

// Keeps the sky, clouds, reflections and far shadows up with the sun: a little each frame, all after a jump.
void refresh(gr_scene* s, const sky::State& state, float hour, float time) {
    const float moved = s->hour < 0 ? 24 : std::fabs(std::remainder(hour - s->hour, 24.0f));
    s->hour = hour;
    auto behind = [&](int slot) {
        const float* sun = s->slots[slot].sun;
        return sun[0] * state.sun[0] + sun[1] * state.sun[1] + sun[2] * state.sun[2];
    };
    if (moved > hourJump) {
        s->step = -1;
        for (int slot = 0; slot < 3; slot++) startSlot(s, slot, state);
        farShadow(s, 0, 0, 1);
        for (int slot = 1; slot < 3; slot++) memcpy(s->slots[slot].proj, s->slots[0].proj, sizeof(s->slots[0].proj));
        for (uint32_t mip = 0; mip < prefilterMips; mip++) filterSky(s, s->turn, mip);
        startClouds(s, state, time);
        clouds(s, 0, 0, 0, cloudWidth, cloudHeight);
        for (int slot = 1; slot < 3; slot++) {
            s->commands->copyTexture(s->farMaps[slot], {}, s->farMaps[0], {});
            s->commands->copyTexture(s->cloudMaps[slot], {}, s->cloudMaps[0], {});
        }
        s->cloudTile = 0;
        return;
    }
    const int next = (s->turn + 2) % 3;
    if (s->step < 0 && behind((s->turn + 1) % 3) < farStep) s->step = 0;
    if (s->step >= 0) {
        // the sky first, then its reflections beside a strip of shadow a frame
        if (s->step == 0) startSlot(s, next, state);
        else {
            if (s->step <= int(prefilterMips)) filterSky(s, next, uint32_t(s->step - 1));
            farShadow(s, next, uint32_t(s->step - 1), farStrips);
        }
        if (s->step++ == int(farStrips)) {
            s->step = -1;
            s->turn = (s->turn + 1) % 3;
        }
    }
    if (s->cloudTile == cloudTiles) {
        s->cloudTile = 0;
        s->cloudTurn = (s->cloudTurn + 1) % 3;
    }
    if (s->cloudTile == 0) startClouds(s, state, time);
    constexpr uint32_t across = cloudWidth / cloudTileWidth;
    clouds(s, (s->cloudTurn + 2) % 3, s->cloudTile % across * cloudTileWidth, s->cloudTile / across * cloudTileHeight,
           cloudTileWidth, cloudTileHeight);
    s->cloudTile++;
}

void lighting(gr_scene* s, const gr_frame& frame, const sky::State& state) {
    FrameConstants& c = s->constants;
    const Slot& from = s->slots[s->turn];
    const Slot& to = s->slots[(s->turn + 1) % 3];
    const float cosine = to.sun[0] * state.sun[0] + to.sun[1] * state.sun[1] + to.sun[2] * state.sun[2];
    const float share = std::min(std::acos(std::min(cosine, 1.0f)) / std::acos(farStep), 1.0f);
    auto mix = [&](float a, float b) { return a + (b - a) * share; };
    for (int i = 0; i < 3; i++) {
        c.sun_direction[i] = state.light[i];
        c.sun_color[i] = state.irradiance[i];
        c.haze[i] = mix(from.ambient.haze[i], to.ambient.haze[i]);
        c.glare[i] = 0.045f * state.irradiance[i];
        c.true_sun[i] = state.sun[i];
        c.moon[i] = frame.moon[i];
        for (int k = 0; k < 9; k++) c.sh[k][i] = mix(from.ambient.sh[k][i], to.ambient.sh[k][i]);
    }
    c.haze[3] = state.night;
    c.glare[3] = state.day;
    c.true_sun[3] = state.strength;
    c.moon[3] = float(s->cloudTile) / cloudTiles;
    c.sun_direction[3] = frame.shadows ? state.strength : 0;
    c.sun_color[3] = s->exposure;
    c.environment[0] = share;
    c.environment[1] = frame.hour / 24 * 6.2831853f;
    c.environment[2] = 2 * shadowExtent / shadowSize;
    c.environment[3] = prefilterMips - 1;
    memcpy(c.far_proj[0], from.proj, sizeof(from.proj));
    memcpy(c.far_proj[1], to.proj, sizeof(to.proj));
    c.far_shadow[0] = share;
    float shift[2];
    lightMatrix(state.light, frame.focus, c.light_proj, shift);
    c.far_shadow[1] = shift[0];
    c.far_shadow[2] = shift[1];
    c.far_shadow[3] = shadowSpan;
    for (int i = 0; i < 3; i++) c.head[i] = frame.focus[i];
    static_assert(sizeof(c.lights) == sizeof(frame.lights));
    std::memcpy(c.lights, frame.lights, sizeof(c.lights));
}

// Reads what the GPU has finished of an earlier frame, before its queries are used again.
void collectTimes(gr_scene* s, Timers& timers) {
    if (!timers.used) return;
    s->shadowMs = s->device->getTimerQueryTime(timers.shadow) * 1000;
    float views = 0;
    for (int i = 0; i < timers.count; i++) views += s->device->getTimerQueryTime(timers.views[i]) * 1000;
    s->viewsMs = views;
    auto read = [&](nvrhi::ITimerQuery* query) {
        const float ms = s->device->getTimerQueryTime(query) * 1000;
        s->device->resetTimerQuery(query);
        return ms;
    };
    std::fill(std::begin(s->partMs), std::end(s->partMs), 0.0f);
    for (int part = 0; part < partWorld; part++) s->partMs[part] = read(timers.frameParts[part]);
    for (int i = 0; i < timers.count; i++)
        for (int part = 0; part < viewParts; part++)
            if (timers.drawn[i][part]) s->partMs[partWorld + part] += read(timers.viewPart[i][part]);
    s->device->resetTimerQuery(timers.shadow);
    for (int i = 0; i < timers.count; i++) s->device->resetTimerQuery(timers.views[i]);
    timers.used = false;
    timers.count = 0;
}

int ok(gr_scene* s) { return s->ctx->messages.errors == 0; }

} // namespace

gr_scene* gr_scene_create(gr_context* ctx, const gr_shader* shaders, uint32_t count) {
    return guard([&]() -> gr_scene* {
        if (count != GR_SHADER_COUNT) throw std::runtime_error("wrong number of shaders");
        auto s = std::make_unique<gr_scene>();
        s->ctx = ctx;
        s->device = ctx->nvrhi;
        s->commands = ctx->commands;
        for (uint32_t i = 0; i < count; i++) {
            const bool compute = i >= GR_PREFILTER_COMP;
            const bool vertex = i == GR_SCENE_VERT || i == GR_SHADOW_VERT || i == GR_TREE_VERT || i == GR_MEADOW_VERT || i == GR_BOARD_VERT || i == GR_FULLSCREEN_VERT;
            const auto type = compute ? nvrhi::ShaderType::Compute
                              : vertex ? nvrhi::ShaderType::Vertex : nvrhi::ShaderType::Pixel;
            s->shaders.push_back(s->device->createShader(nvrhi::ShaderDesc().setShaderType(type),
                                                         shaders[i].code, shaders[i].size));
        }
        createPipelines(s.get());
        createResources(s.get());
        for (Timers& timers : s->timers) {
            timers.shadow = s->device->createTimerQuery();
            for (auto& query : timers.views) query = s->device->createTimerQuery();
            for (auto& query : timers.frameParts) query = s->device->createTimerQuery();
            for (auto& view : timers.viewPart)
                for (auto& query : view) query = s->device->createTimerQuery();
        }
        if (!ok(s.get())) return nullptr;
        return s.release();
    });
}

void gr_scene_destroy(gr_scene* s) {
    auto device = s->device;
    device->waitForIdle();
    delete s;
    device->runGarbageCollection();
}

int gr_scene_add_mesh(gr_scene* s, const void* vertices, uint32_t vertexCount, const uint32_t* indices,
                      uint32_t indexCount, uint32_t flags) {
    return guard([&]() -> int {
        if (!vertexCount || !indexCount || vertexCount > maxVertices - s->vertexCount || indexCount > maxIndices - s->indexCount)
            throw std::runtime_error("no room for the mesh");
        s->commands->open();
        s->commands->writeBuffer(s->vertexBuffer, vertices, size_t(vertexCount) * 32, size_t(s->vertexCount) * 32);
        s->commands->writeBuffer(s->indexBuffer, indices, size_t(indexCount) * 4, size_t(s->indexCount) * 4);
        s->commands->close();
        s->device->executeCommandList(s->commands);
        s->meshes.push_back({s->indexCount, indexCount, int32_t(s->vertexCount), flags});
        s->vertexCount += vertexCount;
        s->indexCount += indexCount;
        return ok(s);
    });
}

int gr_scene_update_vertices(gr_scene* s, uint32_t mesh, const void* vertices, uint32_t vertexCount) {
    return guard([&]() -> int {
        if (mesh >= s->meshes.size() || !vertexCount) throw std::runtime_error("unknown mesh");
        const int32_t base = s->meshes[mesh].vertexOffset;
        if (base < 0 || uint32_t(base) + vertexCount > s->vertexCount) throw std::runtime_error("vertex range out of bounds");
        s->commands->open();
        s->commands->writeBuffer(s->vertexBuffer, vertices, size_t(vertexCount) * 32, size_t(base) * 32);
        s->commands->close();
        s->device->executeCommandList(s->commands);
        return ok(s);
    });
}

int gr_scene_static_casters(gr_scene* s, const void* instances, uint32_t instanceCount, const gr_batch* batches,
                            uint32_t batchCount) {
    return guard([&]() -> int {
        if (instanceCount > maxCasters || s->heights.empty()) throw std::runtime_error("cannot take the scenery");
        s->casterBatches.assign(batches, batches + batchCount);
        s->casters.assign(instanceCount, {});
        for (const gr_batch& batch : s->casterBatches) {
            if (batch.mesh >= s->meshes.size() || batch.first + batch.count > instanceCount)
                throw std::runtime_error("unknown mesh");
            const bool patch = s->meshes[batch.mesh].flags & drapedMesh;
            for (uint32_t i = batch.first; i < batch.first + batch.count; i++) {
                float m[16];
                memcpy(m, static_cast<const uint8_t*>(instances) + size_t(i) * instanceSize, sizeof(m));
                Caster& c = s->casters[i];
                for (int k = 0; k < 3; k++) {
                    c.centre[k] = m[12 + k];
                    c.half[k] = 0.5f * (std::fabs(m[k]) + std::fabs(m[4 + k]) + std::fabs(m[8 + k]));
                }
                // a plant is 1 high, stands on its origin and may spread wider than that
                if (s->meshes[batch.mesh].flags & (leavesMesh | woodMesh)) {
                    c.centre[1] += m[5] / 2;
                    c.half[0] = c.half[2] = 0.9f * std::hypot(m[0], m[2]);
                    c.half[1] = m[5] / 2;
                }
                if (!patch) continue;
                // a patch spans from its corner, at the heights of its samples
                float low = s->highest, high = s->lowest;
                const int x = int(m[12]) + int(landSide) / 2, z = int(m[14]) + int(landSide) / 2, side = int(m[0]);
                for (int v = z; v <= std::min(z + side, int(landSide) - 1); v++)
                    for (int u = x; u <= std::min(x + side, int(landSide) - 1); u++) {
                        low = std::min(low, s->heights[v * landSide + u]);
                        high = std::max(high, s->heights[v * landSide + u]);
                    }
                c.centre[0] += c.half[0];
                c.centre[2] += c.half[2];
                c.centre[1] = (low + high) / 2;
                c.half[1] = (high - low) / 2 + 1;
            }
        }
        s->commands->open();
        s->commands->writeBuffer(s->casterBuffer, instances, size_t(instanceCount) * instanceSize);
        s->commands->setBufferState(s->casterBuffer, nvrhi::ResourceStates::ShaderResource);
        s->commands->close();
        s->device->executeCommandList(s->commands);
        s->hour = -1;
        return ok(s);
    });
}

int gr_scene_set_foliage(gr_scene* s, uint32_t layer, const uint8_t* color, const uint8_t* detail) {
    return guard([&]() -> int {
        if (layer >= foliageLayers) throw std::runtime_error("no such foliage layer");
        s->commands->open();
        for (uint32_t mip = 0, side = foliageSide; mip < foliageMips; mip++, side /= 2) {
            s->commands->writeTexture(s->foliageColor, layer, mip, color, size_t(side) * 4);
            s->commands->writeTexture(s->foliageDetail, layer, mip, detail, size_t(side) * 4);
            color += size_t(side) * side * 4;
            detail += size_t(side) * side * 4;
        }
        s->commands->close();
        s->device->executeCommandList(s->commands);
        return ok(s);
    });
}

int gr_scene_set_land(gr_scene* s, const void* samples, uint32_t count) {
    return guard([&]() -> int {
        if (count != landSamples) throw std::runtime_error("the land has the wrong size");
        s->commands->open();
        s->commands->writeBuffer(s->landBuffer, samples, size_t(count) * landSampleSize);
        s->commands->setBufferState(s->landBuffer, nvrhi::ResourceStates::ShaderResource);
        s->heights.resize(landSamples);
        for (size_t i = 0; i < landSamples; i++)
            memcpy(&s->heights[i], static_cast<const uint8_t*>(samples) + i * landSampleSize, sizeof(float));
        const auto [lowest, highest] = std::minmax_element(s->heights.begin(), s->heights.end());
        s->lowest = *lowest, s->highest = *highest;
        // the normals and the track again as a filtered map, read once a pixel
        std::vector<int8_t> level(size_t(landSamples) * 4);
        const auto* bytes = static_cast<const uint8_t*>(samples);
        for (size_t i = 0; i < landSamples; i++) {
            level[i * 4] = int8_t(bytes[i * landSampleSize + 4]);
            level[i * 4 + 1] = int8_t(bytes[i * landSampleSize + 5]);
            level[i * 4 + 2] = int8_t(bytes[i * landSampleSize + 6] / 2);
        }
        // and the noise that varies over metres, so that the ground need not sample the cube
        std::vector<uint8_t> noise(size_t(landSamples) * 4);
        for (size_t i = 0; i < landSamples; i++) {
            const float x = float(i % landSide) - landSide / 2, z = float(i / landSide) - landSide / 2;
            float y;
            memcpy(&y, bytes + i * landSampleSize, sizeof(y));
            auto at = [&](float scale) { return noiseAt(s, x * scale, y * scale, z * scale); };
            // broad, middle, dirt and which copy of a texture; the meadows' share goes beside the normal
            const float values[4] = {at(0.043f), at(0.23f), at(0.071f), at(0.11f)};
            for (int c = 0; c < 4; c++) noise[i * 4 + c] = uint8_t(std::lround(values[c] * 255));
            level[i * 4 + 3] = int8_t(std::lround(at(0.017f) * 127));
        }
        writeMips(s->commands, s->landMap, std::move(level), landSide, 4);
        writeMips(s->commands, s->landNoise, std::move(noise), landSide, 4);
        s->commands->close();
        s->device->executeCommandList(s->commands);
        return ok(s);
    });
}

void gr_scene_truncate(gr_scene* s, uint32_t meshCount) {
    if (meshCount >= s->meshes.size()) return;
    // later writes are ordered after the frames that still read here
    s->vertexCount = uint32_t(s->meshes[meshCount].vertexOffset);
    s->indexCount = s->meshes[meshCount].firstIndex;
    s->meshes.resize(meshCount);
}

void prepareFrameState(gr_scene* s, const gr_frame* frame) {
    if (frame->instance_count > maxInstances || frame->board_count > maxBoards || frame->quad_count > maxQuads ||
        frame->paint_count > maxPaint)
        throw std::runtime_error("the frame is too large");
    s->batches.assign(frame->batches, frame->batches + frame->batch_count);
    s->shade.assign(frame->casters, frame->casters + frame->caster_count);
    for (const auto* list : {&s->batches, &s->shade})
        for (const gr_batch& batch : *list)
            if (batch.mesh >= s->meshes.size()) throw std::runtime_error("unknown mesh");
    s->boards.assign(frame->boards, frame->boards + frame->board_count);
    s->opaqueBatches = frame->opaque_batches;
    s->placedBatch = frame->placed_batch;
    s->panelBatch = frame->panel_batch;
    s->pointerBatch = frame->pointer_batch;
    s->paint = frame->paint_count > 0;
    s->constants.camera[3] = frame->time;

    s->slot = (s->slot + 1) % timerSlots;
    Timers& timers = s->timers[s->slot];
    collectTimes(s, timers);
    s->device->runGarbageCollection();
}

void writeViewConstants(gr_scene* s, uint32_t eye, const gr_view_constants* view) {
    FrameConstants c = s->constants;
    memcpy(c.view_proj, view->view_proj, sizeof(c.view_proj));
    memcpy(c.world_from_view, view->world_from_view, sizeof(c.world_from_view));
    memcpy(c.view_from_world, view->view_from_world, sizeof(c.view_from_world));
    memcpy(c.tangents, view->tangents, sizeof(c.tangents));
    for (int i = 0; i < 3; i++) c.camera[i] = view->world_from_view[12 + i];
    s->commands->writeBuffer(s->frameBuffers[eye], &c, sizeof(c));
    s->commands->setBufferState(s->frameBuffers[eye], nvrhi::ResourceStates::ConstantBuffer);
}

void recordPrepare(gr_scene* s, const gr_frame* frame, uint32_t eyeCount, const gr_view_constants* views) {
    auto commands = s->commands;
    if (frame->instance_count)
        commands->writeBuffer(s->instanceBuffer, frame->instances, size_t(frame->instance_count) * instanceSize);
    if (frame->quad_count)
        commands->writeBuffer(s->quadBuffer, frame->quads, size_t(frame->quad_count) * sizeof(gr_quad));
    if (frame->paint_count)
        commands->writeBuffer(s->paintBuffer, frame->paint, size_t(frame->paint_count) * 4);
    commands->writeBuffer(s->gridBuffer, frame->grid, sizeof(frame->grid));
    commands->setBufferState(s->gridBuffer, nvrhi::ResourceStates::ConstantBuffer);
    if (frame->grid[3] != 0 && frame->grid_version != s->gridVersion) {
        s->gridVersion = frame->grid_version;
        const int lamps = int(frame->grid[3]) - 1;
        const int grids = lamps > 4 ? 3 : lamps > 0 ? 2 : 1;
        for (int i = 0; i < grids; i++)
            commands->writeTexture(s->grid[i], 0, 0, frame->grid_texels[i], gridX * gridBytes[i],
                                   size_t(gridX) * gridY * gridBytes[i]);
    }
    for (auto& texture : s->grid) commands->setTextureState(texture, nvrhi::AllSubresources, nvrhi::ResourceStates::ShaderResource);
    commands->setBufferState(s->paintBuffer, nvrhi::ResourceStates::ShaderResource);
    commands->setBufferState(s->instanceBuffer, nvrhi::ResourceStates::ShaderResource);
    commands->setBufferState(s->quadBuffer, nvrhi::ResourceStates::ShaderResource);
    commands->setBufferState(s->vertexBuffer, nvrhi::ResourceStates::ShaderResource);
    commands->setBufferState(s->indexBuffer, nvrhi::ResourceStates::IndexBuffer);
    commands->commitBarriers();

    Timers& timers = s->timers[s->slot];
    commands->beginTimerQuery(timers.shadow);
    // once a frame, whatever the number of views
    const sky::State state = sky::state(frame->sun, frame->moon);
    s->exposure = std::max(frame->exposure, 0.01f) * state.exposure;
    commands->beginTimerQuery(timers.frameParts[partRefresh]);
    refresh(s, state, frame->hour, frame->time);
    commands->endTimerQuery(timers.frameParts[partRefresh]);
    lighting(s, *frame, state);
    if (views && eyeCount > 0) {
        for (uint32_t e = 0; e < eyeCount; e++) writeViewConstants(s, e, &views[e]);
    } else {
        commands->writeBuffer(s->frameBuffers[0], &s->constants, sizeof(s->constants));
        commands->setBufferState(s->frameBuffers[0], nvrhi::ResourceStates::ConstantBuffer);
    }
    // every one of them, so that all are in the layout the descriptors name
    transition(s, {{s->farMaps[0], sampledDepth}, {s->farMaps[1], sampledDepth}, {s->farMaps[2], sampledDepth}});
    // the draws are raw Vulkan, so what the compute passes wrote is put back by hand
    transition(s, {{s->prefiltered, nvrhi::ResourceStates::ShaderResource}});
    for (int i = 0; i < 3; i++)
        transition(s, {{s->skyMaps[i], nvrhi::ResourceStates::ShaderResource}, {s->cloudMaps[i], nvrhi::ResourceStates::ShaderResource}});
    transition(s, {{s->shadowMap, nvrhi::ResourceStates::DepthWrite}});
    commands->beginTimerQuery(timers.frameParts[partNearShadow]);
    const auto native = nativeCommands(s);
    auto depth = vk::RenderingAttachmentInfo()
        .setImageView(imageView(s->shadowMap))
        .setImageLayout(vk::ImageLayout::eDepthStencilAttachmentOptimal)
        .setLoadOp(vk::AttachmentLoadOp::eClear)
        .setStoreOp(vk::AttachmentStoreOp::eStore)
        .setClearValue(vk::ClearDepthStencilValue(1.0f));
    beginPass(native, 2 * shadowSize, shadowSize, nullptr, &depth);
    if (frame->shadows) {
        auto draw = [&](float x, float y, float side, int32_t left) {
            native.setViewport(0, vk::Viewport(x, y, side, -side, 0, 1));
            native.setScissor(0, vk::Rect2D({left, 0}, {shadowSize, shadowSize}));
            drawShadows(s, native, s->batches, frame->shadow_batches);
            drawShadows(s, native, s->shade, s->shade.size());
        };
        // the near square is the middle one's viewport enlarged, so both share a matrix
        constexpr float half = shadowSize / 2, wide = half * shadowSpan;
        const float* shift = s->constants.far_shadow + 1;
        draw((shift[0] + 1) * half - wide, (1 - shift[1]) * half + wide, 2 * wide, 0);
        draw(shadowSize, shadowSize, shadowSize, shadowSize);
    }
    native.endRendering();
    transition(s, {{s->shadowMap, sampledDepth}});
    commands->endTimerQuery(timers.frameParts[partNearShadow]);
    commands->endTimerQuery(timers.shadow);
    timers.used = true;
}

void recordView(gr_scene* s, gr_target* target, uint32_t eye, int ssao, int bloom, int vignette, uint32_t samples) {
    const auto& desc = target->texture->getDesc();
    Screen& screen = *screenFor(s, desc.width, desc.height, samples, eye);
    const MainPipelines& mp = mainPipelinesFor(s, samples);
    Timers& timers = s->timers[s->slot];
    const bool timed = timers.used && timers.count < maxViews;
    if (timed) s->commands->beginTimerQuery(timers.views[timers.count]);
    auto part = [&](Part which, bool on, auto&& record) {
        if (timed) timers.drawn[timers.count][which - partWorld] = on;
        if (!on) return;
        nvrhi::ITimerQuery* query = timed ? timers.viewPart[timers.count][which - partWorld].Get() : nullptr;
        if (query) s->commands->beginTimerQuery(query);
        record();
        if (query) s->commands->endTimerQuery(query);
    };
    part(partWorld, true, [&] { mainPass(s, screen, mp, s->sceneSets[eye][s->turn], s->skySets[eye][s->turn][s->cloudTurn]); });
    part(partSsao, ssao, [&] { occlusion(s, screen); });
    part(partBloom, bloom, [&] { glow(s, screen); });
    const float values[4] = {s->exposure, ssao ? 1.0f : 0.0f, bloom ? 1.0f : 0.0f, vignette ? 1.0f : 0.0f};
    // unused inputs must still be in the layout their descriptors name
    transition(s, {{screen.aoBlurred, nvrhi::ResourceStates::ShaderResource},
                   {screen.bloom[0], nvrhi::ResourceStates::ShaderResource}});
    part(partComposite, true, [&] { fullscreen(s, target->texture, s->composite, screen.composite, values, false, outputFormat); });
    if (timed) s->commands->endTimerQuery(timers.views[timers.count++]);
}

int gr_scene_prepare(gr_scene* s, const gr_frame* frame) {
    return guard([&]() -> int {
        prepareFrameState(s, frame);
        auto commands = s->commands;
        commands->open();
        recordPrepare(s, frame, 0, nullptr);
        commands->clearState();
        commands->close();
        s->device->executeCommandList(commands);
        return ok(s);
    });
}

int gr_scene_draw(gr_scene* s, gr_target* target, const gr_view_constants* view, int ssao, int bloom, int vignette, int msaa) {
    return guard([&]() -> int {
        const uint32_t samples = clampSamples(msaa);
        auto commands = s->commands;
        commands->open();
        writeViewConstants(s, 0, view);
        commands->commitBarriers();
        recordView(s, target, 0, ssao, bloom, vignette, samples);
        commands->clearState();
        commands->close();
        s->device->executeCommandList(commands);
        return ok(s);
    });
}

int gr_scene_render(gr_scene* s, const gr_frame* frame, gr_target* const* targets, const gr_view_constants* views,
                    uint32_t view_count, int ssao, int bloom, int vignette, int msaa) {
    return guard([&]() -> int {
        if (view_count == 0 || view_count > maxEyes) throw std::runtime_error("invalid view count");
        const uint32_t samples = clampSamples(msaa);
        prepareFrameState(s, frame);
        auto commands = s->commands;
        commands->open();
        recordPrepare(s, frame, view_count, views);
        for (uint32_t eye = 0; eye < view_count; eye++)
            recordView(s, targets[eye], eye, ssao, bloom, vignette, samples);
        commands->clearState();
        commands->close();
        s->device->executeCommandList(commands);
        return ok(s);
    });
}

void gr_scene_gpu_time(gr_scene* s, float* shadowMs, float* viewsMs, float* partMs) {
    *shadowMs = s->shadowMs;
    *viewsMs = s->viewsMs;
    std::copy(std::begin(s->partMs), std::end(s->partMs), partMs);
}
