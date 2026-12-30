// Plays what the caller renders on the default output, as 48 kHz stereo floats.
#import <AudioToolbox/AudioToolbox.h>
#include <cstdint>

typedef void (*gr_audio_render)(void* user, float* stereo, uint32_t frames);

struct gr_audio {
    AudioUnit unit;
    gr_audio_render render;
    void* user;
};

static OSStatus pull(void* context, AudioUnitRenderActionFlags*, const AudioTimeStamp*, UInt32, UInt32 frames, AudioBufferList* data) {
    gr_audio* audio = static_cast<gr_audio*>(context);
    audio->render(audio->user, static_cast<float*>(data->mBuffers[0].mData), frames);
    return noErr;
}

extern "C" void gr_audio_stop(gr_audio* audio) {
    AudioOutputUnitStop(audio->unit);
    AudioComponentInstanceDispose(audio->unit);
    delete audio;
}

extern "C" gr_audio* gr_audio_start(gr_audio_render render, void* user) {
    AudioComponentDescription description = {kAudioUnitType_Output, kAudioUnitSubType_DefaultOutput, kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent component = AudioComponentFindNext(nullptr, &description);
    gr_audio* audio = new gr_audio{nullptr, render, user};
    if (!component || AudioComponentInstanceNew(component, &audio->unit) != noErr) {
        delete audio;
        return nullptr;
    }
    AudioStreamBasicDescription format = {48000, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0};
    AURenderCallbackStruct callback = {pull, audio};
    if (AudioUnitSetProperty(audio->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &format, sizeof format) != noErr ||
        AudioUnitSetProperty(audio->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &callback, sizeof callback) != noErr ||
        AudioUnitInitialize(audio->unit) != noErr || AudioOutputUnitStart(audio->unit) != noErr) {
        gr_audio_stop(audio);
        return nullptr;
    }
    return audio;
}
