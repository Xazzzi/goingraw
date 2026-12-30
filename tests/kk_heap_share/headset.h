// A stand-in for the OXRSys headset client: connects over loopback TCP, sends tracking, decodes the video.
#pragma once
#include "common.h"

#include "Protocol.h"

#import <CoreMedia/CoreMedia.h>
#import <VideoToolbox/VideoToolbox.h>

#include <algorithm>
#include <arpa/inet.h>
#include <atomic>
#include <functional>
#include <map>
#include <mutex>
#include <netinet/in.h>
#include <sys/socket.h>
#include <thread>
#include <unistd.h>

using namespace oxr::protocol;

inline int Connect(uint16_t port)
{
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_port = htons(port);
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    for (int attempt = 0; attempt < 100; ++attempt)
    {
        const int s = socket(AF_INET, SOCK_STREAM, 0);
        if (connect(s, reinterpret_cast<sockaddr*>(&address), sizeof(address)) == 0)
            return s;
        close(s);
        usleep(50'000);
    }
    REQUIRE(!"runtime is not listening");
    return -1;
}

inline bool ReadAll(int s, void* out, size_t size)
{
    for (size_t done = 0; done < size;)
    {
        const ssize_t n = recv(s, static_cast<char*>(out) + done, size - done, 0);
        if (n <= 0)
            return false;
        done += size_t(n);
    }
    return true;
}

struct Headset
{
    int control = -1, video = -1, tracking = -1;
    std::thread reader, listener;
    std::atomic_uint audioFrames{0};
    std::atomic_int audioPeak{0};
    std::vector<uint8_t> parameterSets[3];
    CMFormatDescriptionRef format = nullptr;
    VTDecompressionSessionRef decoder = nullptr;
    std::vector<uint8_t> pending;
    uint32_t pendingFrame = 0;
    std::atomic_uint frames{0}, decoded{0};
    CVPixelBufferRef last = nullptr;
    std::mutex poseMutex;
    std::map<uint32_t, TcpRenderPose> poses;
    std::function<void(const TcpRenderPose&, CVPixelBufferRef)> onFrame;
    uint32_t refreshRateHz = 90;
    uint32_t capabilities = 0;
    ServerAnnounce announce{};

    static void OnDecoded(void* self, void* frameIndex, OSStatus status, VTDecodeInfoFlags, CVImageBufferRef image, CMTime,
                          CMTime)
    {
        auto* headset = static_cast<Headset*>(self);
        if (status != noErr || !image)
            return;
        CVPixelBufferRelease(headset->last);
        headset->last = CVPixelBufferRetain(image);
        ++headset->decoded;
        if (!headset->onFrame)
            return;
        std::unique_lock lock(headset->poseMutex);
        const auto pose = headset->poses.find(uint32_t(uintptr_t(frameIndex)));
        if (pose == headset->poses.end())
            return;
        const TcpRenderPose found = pose->second;
        lock.unlock();
        headset->onFrame(found, image);
    }

    void Start()
    {
        control = Connect(CONTROL_PORT);
        video = Connect(VIDEO_PORT);
        tracking = Connect(TRACKING_PORT);
        usleep(200'000);
        ReadAnnounce();
        struct
        {
            TcpRecordHeader header;
            ClientConnect connect{};
        } message;
        message.header.type = TcpRecordType::ClientConnect;
        message.header.payloadSize = sizeof(ClientConnect);
        message.connect.refreshRateHz = refreshRateHz;
        message.connect.supportedCodecs = CLIENT_CODEC_CAPABILITY_H265;
        message.connect.clientCapabilities = capabilities;
        strcpy(message.connect.deviceName, "Quest 3 (test)");
        REQUIRE(send(control, &message.header, sizeof(message.header), 0) == sizeof(message.header));
        REQUIRE(send(control, &message.connect, sizeof(message.connect), 0) == sizeof(message.connect));
        reader = std::thread([this] { Read(); });
        listener = std::thread([this] { Listen(); });
    }

    // The runtime's first record on the control connection.
    void ReadAnnounce()
    {
        TcpRecordHeader header;
        REQUIRE(ReadAll(control, &header, sizeof(header)));
        REQUIRE(header.magic == TCP_RECORD_MAGIC && header.type == TcpRecordType::ServerAnnounce);
        std::vector<uint8_t> payload(header.payloadSize);
        REQUIRE(ReadAll(control, payload.data(), payload.size()));
        memcpy(&announce, payload.data(), std::min(payload.size(), sizeof(announce)));
    }

    template <typename T>
    static void Send(int socket, TcpRecordType type, const T& payload)
    {
        TcpRecordHeader header;
        header.type = type;
        header.payloadSize = sizeof(payload);
        send(socket, &header, sizeof(header), 0);
        send(socket, &payload, sizeof(payload), 0);
    }

    void Track(const TrackingPacket& packet) { Send(tracking, TcpRecordType::Tracking, packet); }

    template <typename T>
    void Control(const T& payload) { Send(control, TcpRecordType::Control, payload); }

    void Stop()
    {
        shutdown(video, SHUT_RDWR);
        reader.join();
        shutdown(control, SHUT_RDWR);
        listener.join();
        for (int s : {control, video, tracking})
            close(s);
    }

    // Drains the control connection, which haptics and the app's sound come over.
    void Listen()
    {
        TcpRecordHeader header;
        while (ReadAll(control, &header, sizeof(header)))
        {
            std::vector<uint8_t> payload(header.payloadSize);
            if (!ReadAll(control, payload.data(), payload.size()))
                break;
            if (header.type != TcpRecordType::Control || payload.empty() || payload[0] != uint8_t(ControlType::Audio))
                continue;
            AudioChunk chunk{};
            memcpy(&chunk, payload.data(), std::min(payload.size(), sizeof(chunk)));
            audioFrames += chunk.frames;
            for (int i = 0; i < chunk.frames * 2; ++i)
                audioPeak = std::max(audioPeak.load(), std::abs(int(chunk.samples[i])));
        }
    }

    void Read()
    {
        TcpRecordHeader header;
        while (ReadAll(video, &header, sizeof(header)))
        {
            REQUIRE(header.magic == TCP_RECORD_MAGIC);
            std::vector<uint8_t> payload(header.payloadSize);
            if (!ReadAll(video, payload.data(), payload.size()))
                break;
            if (header.type == TcpRecordType::RenderPose)
            {
                TcpRenderPose pose;
                memcpy(&pose, payload.data(), sizeof(pose));
                std::scoped_lock lock(poseMutex);
                poses[pose.frameIndex] = pose;
            }
            if (header.type != TcpRecordType::VideoNal)
                continue;
            TcpVideoNalHeader nal;
            memcpy(&nal, payload.data(), sizeof(nal));
            REQUIRE(nal.codec == uint8_t(VideoCodec::H265));
            @autoreleasepool
            {
                SplitNals(nal, payload.data() + sizeof(nal), payload.data() + payload.size());
            }
        }
        Decode();
        if (decoder)
            VTDecompressionSessionWaitForAsynchronousFrames(decoder);
    }

    // A record holds one NAL unit or a whole frame of them, each after a 4-byte start code.
    void SplitNals(const TcpVideoNalHeader& nal, const uint8_t* data, const uint8_t* end)
    {
        static constexpr uint8_t startCode[] = {0, 0, 0, 1};
        while (data != end)
        {
            const uint8_t* next = std::search(data + 4, end, startCode, startCode + 4);
            OnNal(nal, data + 4, size_t(next - data - 4));
            data = next;
        }
    }

    void OnNal(const TcpVideoNalHeader& nal, const uint8_t* data, size_t size)
    {
        if (nal.frameIndex != pendingFrame)
        {
            Decode();
            pendingFrame = nal.frameIndex;
        }
        const uint32_t type = (data[0] >> 1) & 63;
        if (type >= 32 && type <= 34)
            parameterSets[type - 32].assign(data, data + size);
        if (type >= 32)
            return;
        const uint32_t length = htonl(uint32_t(size));
        const auto* prefix = reinterpret_cast<const uint8_t*>(&length);
        pending.insert(pending.end(), prefix, prefix + 4);
        pending.insert(pending.end(), data, data + size);
    }

    void Decode()
    {
        if (pending.empty() || parameterSets[2].empty())
            return;
        ++frames;
        if (!decoder)
        {
            const uint8_t* sets[3];
            size_t sizes[3];
            for (int i = 0; i < 3; ++i)
            {
                sets[i] = parameterSets[i].data();
                sizes[i] = parameterSets[i].size();
            }
            REQUIRE(CMVideoFormatDescriptionCreateFromHEVCParameterSets(nullptr, 3, sets, sizes, 4, nullptr,
                                                                       &format) == noErr);
            NSDictionary* attributes = @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)};
            VTDecompressionOutputCallbackRecord callback{OnDecoded, this};
            REQUIRE(VTDecompressionSessionCreate(nullptr, format, nullptr, (__bridge CFDictionaryRef)attributes,
                                                 &callback, &decoder) == noErr);
        }
        CMBlockBufferRef block = nullptr;
        CMSampleBufferRef sample = nullptr;
        const size_t size = pending.size();
        REQUIRE(CMBlockBufferCreateWithMemoryBlock(nullptr, nullptr, size, nullptr, nullptr, 0, size,
                                                   kCMBlockBufferAssureMemoryNowFlag, &block) == noErr);
        CMBlockBufferReplaceDataBytes(pending.data(), block, 0, size);
        REQUIRE(CMSampleBufferCreateReady(nullptr, block, format, 1, 0, nullptr, 1, &size, &sample) == noErr);
        VTDecompressionSessionDecodeFrame(decoder, sample, 0, reinterpret_cast<void*>(uintptr_t(pendingFrame)), nullptr);
        CFRelease(sample);
        CFRelease(block);
        pending.clear();
    }
};
