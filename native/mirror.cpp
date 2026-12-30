#include "gr_internal.h"

#include <stdexcept>

#include "mirror_internal.h"

static constexpr int64_t minInterval = 13'000'000; // about 60 pictures a second of the headset's 120

struct Slot {
    enum State { Free, Copying, Showing };
    State state = Free;
    std::atomic<bool> shown{false};
    nvrhi::StagingTextureHandle pixels;
    nvrhi::EventQueryHandle copied;
};

struct EyeCopies {
    nvrhi::DeviceHandle device;
    nvrhi::TextureHandle half;
    Slot slots[2];
    int64_t lastTime = 0;
};

static void collect(gr_mirror* m, Slot& slot) {
    auto& device = m->copies->device;
    if (slot.state == Slot::Showing && slot.shown) {
        device->unmapStagingTexture(slot.pixels);
        slot.state = Slot::Free;
    }
    if (slot.state != Slot::Copying || !device->pollEventQuery(slot.copied)) return;
    device->resetEventQuery(slot.copied);
    size_t pitch = 0;
    const void* pixels = device->mapStagingTexture(slot.pixels, {}, nvrhi::CpuAccessMode::Read, &pitch);
    if (!pixels) throw std::runtime_error("cannot read the eye's picture");
    const auto& desc = slot.pixels->getDesc();
    slot.state = Slot::Showing;
    slot.shown = false;
    postPicture(m, {pixels, pitch, desc.width, desc.height}, &slot.shown);
}

static EyeCopies* createCopies(gr_context* ctx, const nvrhi::TextureDesc& eye) {
    auto c = std::make_unique<EyeCopies>();
    c->device = ctx->nvrhi;
    // the eye's image is sRGB, so this one must be too for the blit to keep its values
    const auto desc = colorDesc(eye.width / 2, eye.height / 2, nvrhi::ResourceStates::CopyDest)
                          .setFormat(nvrhi::Format::SBGRA8_UNORM);
    c->half = c->device->createTexture(desc);
    bool created = c->half != nullptr;
    for (Slot& slot : c->slots) {
        slot.pixels = c->device->createStagingTexture(desc, nvrhi::CpuAccessMode::Read);
        slot.copied = c->device->createEventQuery();
        created = created && slot.pixels && slot.copied;
    }
    if (!created) throw std::runtime_error("cannot create the window's pictures");
    return c.release();
}

static void copyEye(EyeCopies* c, gr_context* ctx, nvrhi::ITexture* eye, Slot& slot) {
    const auto& from = eye->getDesc();
    const auto& to = c->half->getDesc();
    auto commands = ctx->commands;
    commands->open();
    commands->setTextureState(eye, nvrhi::AllSubresources, nvrhi::ResourceStates::CopySource);
    commands->setTextureState(c->half, nvrhi::AllSubresources, nvrhi::ResourceStates::CopyDest);
    commands->commitBarriers();
    const auto layers = vk::ImageSubresourceLayers(vk::ImageAspectFlagBits::eColor, 0, 0, 1);
    const auto blit = vk::ImageBlit()
        .setSrcSubresource(layers)
        .setSrcOffsets({vk::Offset3D(0, 0, 0), vk::Offset3D(int32_t(from.width), int32_t(from.height), 1)})
        .setDstSubresource(layers)
        .setDstOffsets({vk::Offset3D(0, 0, 0), vk::Offset3D(int32_t(to.width), int32_t(to.height), 1)});
    vk::CommandBuffer(VkCommandBuffer(commands->getNativeObject(nvrhi::ObjectTypes::VK_CommandBuffer)))
        .blitImage(VkImage(eye->getNativeObject(nvrhi::ObjectTypes::VK_Image)), vk::ImageLayout::eTransferSrcOptimal,
                   VkImage(c->half->getNativeObject(nvrhi::ObjectTypes::VK_Image)),
                   vk::ImageLayout::eTransferDstOptimal, blit, vk::Filter::eLinear);
    commands->copyTexture(slot.pixels, {}, c->half, {});
    commands->close();
    c->device->executeCommandList(commands);
    c->device->setEventQuery(slot.copied, nvrhi::CommandQueue::Graphics);
    slot.state = Slot::Copying;
}

void gr_mirror_frame(gr_mirror* m, gr_context* ctx, gr_target* eye, int64_t time) {
    const bool done = guard([&] {
        if (m->copies)
            for (Slot& slot : m->copies->slots) collect(m, slot);
        if (!m->visible) return true;
        if (!m->copies) m->copies = createCopies(ctx, eye->texture->getDesc());
        if (time - m->copies->lastTime < minInterval) return true;
        for (Slot& slot : m->copies->slots) {
            if (slot.state != Slot::Free) continue;
            copyEye(m->copies, ctx, eye->texture, slot);
            m->copies->lastTime = time;
            break;
        }
        return true;
    });
    // the headset goes on without the window
    if (!done) gr_mirror_show(m, 0);
}

void gr_mirror_release(gr_mirror* m) {
    if (!m->copies) return;
    waitForPictures();
    for (Slot& slot : m->copies->slots)
        if (slot.state == Slot::Showing) m->copies->device->unmapStagingTexture(slot.pixels);
    delete m->copies;
    m->copies = nullptr;
}
