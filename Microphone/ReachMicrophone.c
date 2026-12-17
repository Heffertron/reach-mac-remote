// Reach Microphone: a virtual microphone for macOS.
//
// It has two ends that share one buffer:
//   • Reach Microphone, which every Mac app can choose as its input.
//   • A hidden output that Reach Companion plays the phone's voice into.
// Whatever is written to the output at a sample time is read from the microphone at the same sample time.
// It keeps about a third of a second of sound in memory and has no file or network access.

#include <CoreAudio/AudioServerPlugIn.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>

enum {
    kMic = 2,
    kMicStream = 3,
    kFeed = 4,
    kFeedStream = 5,
};

#define kRate 48000.0
#define kRingFrames 16384
#define kMicUID "com.chrishefferman.reach.microphone"
#define kFeedUID "com.chrishefferman.reach.microphone.feed"

static AudioServerPlugInHostRef gHost = NULL;
static atomic_uint gReferences = 0;
static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static UInt32 gRunning[2] = {0, 0};       // Guarded by gLock: the microphone, then the feed.
static _Atomic UInt64 gAnchor = 0;        // Host time of sample zero, shared so both ends agree on the time.
static Float64 gTicksPerFrame = 0;
static Float32 gRing[kRingFrames];
static _Atomic SInt64 gWrittenTo = 0;     // The sample time just after the newest sound in the ring.

static int Slot(AudioObjectID device) { return device == kMic ? 0 : 1; }

static AudioStreamBasicDescription Format(void) {
    AudioStreamBasicDescription format = {
        .mSampleRate = kRate,
        .mFormatID = kAudioFormatLinearPCM,
        .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagsNativeEndian | kAudioFormatFlagIsPacked,
        .mBytesPerPacket = 4, .mFramesPerPacket = 1, .mBytesPerFrame = 4, .mChannelsPerFrame = 1, .mBitsPerChannel = 32,
    };
    return format;
}

// MARK: - Properties

// Every question about size, presence or value goes through here, so the three can't disagree.
// `data` is NULL when only the size is wanted.
#define REPLY(type, value)                                          \
    do {                                                            \
        *outSize = sizeof(type);                                    \
        if (data == NULL) return noErr;                             \
        if (room < sizeof(type)) return kAudioHardwareBadPropertySizeError; \
        *(type *)data = (value);                                    \
        return noErr;                                               \
    } while (0)

static OSStatus ReplyObjects(const AudioObjectID *objects, UInt32 count, UInt32 room, UInt32 *outSize, void *data) {
    UInt32 fits = count;
    if (data != NULL) {
        if (room / sizeof(AudioObjectID) < fits) fits = room / sizeof(AudioObjectID);
        for (UInt32 index = 0; index < fits; index++) ((AudioObjectID *)data)[index] = objects[index];
    }
    *outSize = fits * sizeof(AudioObjectID);
    return noErr;
}

static OSStatus PlugInProperty(const AudioObjectPropertyAddress *address, UInt32 qualifierSize, const void *qualifier,
                               UInt32 room, UInt32 *outSize, void *data) {
    static const AudioObjectID devices[] = {kMic, kFeed};
    switch (address->mSelector) {
        case kAudioObjectPropertyBaseClass: REPLY(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: REPLY(AudioClassID, kAudioPlugInClassID);
        case kAudioObjectPropertyOwner: REPLY(AudioObjectID, kAudioObjectUnknown);
        case kAudioObjectPropertyManufacturer: REPLY(CFStringRef, CFSTR("Reach"));
        case kAudioObjectPropertyOwnedObjects:
        case kAudioPlugInPropertyDeviceList: return ReplyObjects(devices, 2, room, outSize, data);
        case kAudioPlugInPropertyBoxList: return ReplyObjects(NULL, 0, room, outSize, data);
        case kAudioPlugInPropertyTranslateUIDToBox: REPLY(AudioObjectID, kAudioObjectUnknown);
        case kAudioPlugInPropertyTranslateUIDToDevice: {
            AudioObjectID found = kAudioObjectUnknown;
            if (data != NULL) {
                if (qualifierSize != sizeof(CFStringRef) || qualifier == NULL) return kAudioHardwareBadPropertySizeError;
                CFStringRef uid = *(const CFStringRef *)qualifier;
                if (uid != NULL && CFEqual(uid, CFSTR(kMicUID))) found = kMic;
                if (uid != NULL && CFEqual(uid, CFSTR(kFeedUID))) found = kFeed;
            }
            REPLY(AudioObjectID, found);
        }
        case kAudioPlugInPropertyResourceBundle: REPLY(CFStringRef, CFSTR(""));
        default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus DeviceProperty(AudioObjectID device, const AudioObjectPropertyAddress *address, UInt32 room,
                               UInt32 *outSize, void *data) {
    const bool mic = device == kMic;
    const AudioObjectID stream = mic ? kMicStream : kFeedStream;
    const AudioObjectPropertyScope side = mic ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput;
    const bool onSide = address->mScope == side || address->mScope == kAudioObjectPropertyScopeGlobal;
    switch (address->mSelector) {
        case kAudioObjectPropertyBaseClass: REPLY(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: REPLY(AudioClassID, kAudioDeviceClassID);
        case kAudioObjectPropertyOwner: REPLY(AudioObjectID, kAudioObjectPlugInObject);
        case kAudioObjectPropertyName: REPLY(CFStringRef, mic ? CFSTR("Reach Microphone") : CFSTR("Reach Microphone Feed"));
        case kAudioObjectPropertyManufacturer: REPLY(CFStringRef, CFSTR("Reach"));
        case kAudioObjectPropertyOwnedObjects:
        case kAudioDevicePropertyStreams: return ReplyObjects(&stream, onSide ? 1 : 0, room, outSize, data);
        case kAudioObjectPropertyControlList: return ReplyObjects(NULL, 0, room, outSize, data);
        case kAudioDevicePropertyDeviceUID: REPLY(CFStringRef, mic ? CFSTR(kMicUID) : CFSTR(kFeedUID));
        case kAudioDevicePropertyModelUID: REPLY(CFStringRef, CFSTR("com.chrishefferman.reach.microphone.model"));
        case kAudioDevicePropertyTransportType: REPLY(UInt32, kAudioDeviceTransportTypeVirtual);
        case kAudioDevicePropertyRelatedDevices: return ReplyObjects(&device, 1, room, outSize, data);
        case kAudioDevicePropertyClockDomain: REPLY(UInt32, 0);
        case kAudioDevicePropertyDeviceIsAlive: REPLY(UInt32, 1);
        case kAudioDevicePropertyDeviceIsRunning: {
            pthread_mutex_lock(&gLock);
            UInt32 running = gRunning[Slot(device)] > 0;
            pthread_mutex_unlock(&gLock);
            REPLY(UInt32, running);
        }
        case kAudioDevicePropertyDeviceCanBeDefaultDevice: REPLY(UInt32, mic && address->mScope != kAudioObjectPropertyScopeOutput);
        case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice: REPLY(UInt32, 0);
        case kAudioDevicePropertyLatency: REPLY(UInt32, 0);
        case kAudioDevicePropertySafetyOffset: REPLY(UInt32, 0);
        case kAudioDevicePropertyNominalSampleRate: REPLY(Float64, kRate);
        case kAudioDevicePropertyAvailableNominalSampleRates: {
            AudioValueRange range = {kRate, kRate};
            REPLY(AudioValueRange, range);
        }
        case kAudioDevicePropertyIsHidden: REPLY(UInt32, mic ? 0 : 1);
        case kAudioDevicePropertyZeroTimeStampPeriod: REPLY(UInt32, kRingFrames);
        case kAudioDevicePropertyPreferredChannelsForStereo: {
            *outSize = 2 * sizeof(UInt32);
            if (data == NULL) return noErr;
            if (room < *outSize) return kAudioHardwareBadPropertySizeError;
            ((UInt32 *)data)[0] = 1;
            ((UInt32 *)data)[1] = 1;
            return noErr;
        }
        case kAudioDevicePropertyPreferredChannelLayout: {
            AudioChannelLayout layout = {.mChannelLayoutTag = kAudioChannelLayoutTag_Mono};
            REPLY(AudioChannelLayout, layout);
        }
        default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus StreamProperty(AudioObjectID stream, const AudioObjectPropertyAddress *address, UInt32 room,
                               UInt32 *outSize, void *data) {
    const bool mic = stream == kMicStream;
    switch (address->mSelector) {
        case kAudioObjectPropertyBaseClass: REPLY(AudioClassID, kAudioObjectClassID);
        case kAudioObjectPropertyClass: REPLY(AudioClassID, kAudioStreamClassID);
        case kAudioObjectPropertyOwner: REPLY(AudioObjectID, mic ? kMic : kFeed);
        case kAudioObjectPropertyOwnedObjects: return ReplyObjects(NULL, 0, room, outSize, data);
        case kAudioStreamPropertyIsActive: REPLY(UInt32, 1);
        case kAudioStreamPropertyDirection: REPLY(UInt32, mic ? 1 : 0);
        case kAudioStreamPropertyTerminalType: REPLY(UInt32, mic ? kAudioStreamTerminalTypeMicrophone : kAudioStreamTerminalTypeLine);
        case kAudioStreamPropertyStartingChannel: REPLY(UInt32, 1);
        case kAudioStreamPropertyLatency: REPLY(UInt32, 0);
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat: REPLY(AudioStreamBasicDescription, Format());
        case kAudioStreamPropertyAvailableVirtualFormats:
        case kAudioStreamPropertyAvailablePhysicalFormats: {
            AudioStreamRangedDescription range = {Format(), {kRate, kRate}};
            REPLY(AudioStreamRangedDescription, range);
        }
        default: return kAudioHardwareUnknownPropertyError;
    }
}

static OSStatus Property(AudioObjectID object, const AudioObjectPropertyAddress *address, UInt32 qualifierSize,
                         const void *qualifier, UInt32 room, UInt32 *outSize, void *data) {
    switch (object) {
        case kAudioObjectPlugInObject: return PlugInProperty(address, qualifierSize, qualifier, room, outSize, data);
        case kMic:
        case kFeed: return DeviceProperty(object, address, room, outSize, data);
        case kMicStream:
        case kFeedStream: return StreamProperty(object, address, room, outSize, data);
        default: return kAudioHardwareBadObjectError;
    }
}

// MARK: - The driver interface

static AudioServerPlugInDriverInterface gInterface;
static AudioServerPlugInDriverInterface *gInterfacePointer = &gInterface;
static AudioServerPlugInDriverRef gDriver = &gInterfacePointer;

static HRESULT QueryInterface(void *driver, REFIID iid, LPVOID *out) {
    if (driver != gDriver || out == NULL) return kAudioHardwareBadObjectError;
    CFUUIDRef wanted = CFUUIDCreateFromUUIDBytes(NULL, iid);
    bool known = CFEqual(wanted, IUnknownUUID) || CFEqual(wanted, kAudioServerPlugInDriverInterfaceUUID);
    CFRelease(wanted);
    if (!known) return E_NOINTERFACE;
    atomic_fetch_add(&gReferences, 1);
    *out = gDriver;
    return S_OK;
}

static ULONG AddRef(void *driver) { return driver == gDriver ? atomic_fetch_add(&gReferences, 1) + 1 : 0; }

static ULONG ReleaseRef(void *driver) {
    if (driver != gDriver) return 0;
    unsigned count = atomic_load(&gReferences);
    return count > 0 ? atomic_fetch_sub(&gReferences, 1) - 1 : 0;
}

static OSStatus Initialize(AudioServerPlugInDriverRef driver, AudioServerPlugInHostRef host) {
    if (driver != gDriver) return kAudioHardwareBadObjectError;
    gHost = host;
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    Float64 ticksPerSecond = (Float64)base.denom / (Float64)base.numer * 1e9;
    gTicksPerFrame = ticksPerSecond / kRate;
    return noErr;
}

static OSStatus CreateDevice(AudioServerPlugInDriverRef driver, CFDictionaryRef description,
                             const AudioServerPlugInClientInfo *client, AudioObjectID *out) {
#pragma unused(driver, description, client, out)
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus DestroyDevice(AudioServerPlugInDriverRef driver, AudioObjectID device) {
#pragma unused(driver, device)
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus ClientChange(AudioServerPlugInDriverRef driver, AudioObjectID device, const AudioServerPlugInClientInfo *client) {
#pragma unused(client)
    return driver == gDriver && (device == kMic || device == kFeed) ? noErr : kAudioHardwareBadObjectError;
}

static OSStatus ConfigurationChange(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt64 action, void *info) {
#pragma unused(action, info)
    return driver == gDriver && (device == kMic || device == kFeed) ? noErr : kAudioHardwareBadObjectError;
}

static Boolean HasProperty(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client,
                           const AudioObjectPropertyAddress *address) {
#pragma unused(client)
    UInt32 size = 0;
    return driver == gDriver && address != NULL && Property(object, address, 0, NULL, 0, &size, NULL) == noErr;
}

static Boolean Settable(AudioObjectID object, AudioObjectPropertySelector selector) {
    if (object == kMic || object == kFeed) return selector == kAudioDevicePropertyNominalSampleRate;
    if (object == kMicStream || object == kFeedStream) {
        return selector == kAudioStreamPropertyVirtualFormat || selector == kAudioStreamPropertyPhysicalFormat
            || selector == kAudioStreamPropertyIsActive;
    }
    return false;
}

static OSStatus IsPropertySettable(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client,
                                   const AudioObjectPropertyAddress *address, Boolean *out) {
    if (driver != gDriver) return kAudioHardwareBadObjectError;
    if (address == NULL || out == NULL) return kAudioHardwareIllegalOperationError;
    if (!HasProperty(driver, object, client, address)) return kAudioHardwareUnknownPropertyError;
    *out = Settable(object, address->mSelector);
    return noErr;
}

static OSStatus GetPropertyDataSize(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client,
                                    const AudioObjectPropertyAddress *address, UInt32 qualifierSize, const void *qualifier,
                                    UInt32 *outSize) {
#pragma unused(client)
    if (driver != gDriver) return kAudioHardwareBadObjectError;
    if (address == NULL || outSize == NULL) return kAudioHardwareIllegalOperationError;
    return Property(object, address, qualifierSize, qualifier, 0, outSize, NULL);
}

static OSStatus GetPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client,
                                const AudioObjectPropertyAddress *address, UInt32 qualifierSize, const void *qualifier,
                                UInt32 room, UInt32 *outSize, void *data) {
#pragma unused(client)
    if (driver != gDriver) return kAudioHardwareBadObjectError;
    if (address == NULL || outSize == NULL || data == NULL) return kAudioHardwareIllegalOperationError;
    return Property(object, address, qualifierSize, qualifier, room, outSize, data);
}

// There is one format and one rate, so setting either only checks that it's the one there is.
static OSStatus SetPropertyData(AudioServerPlugInDriverRef driver, AudioObjectID object, pid_t client,
                                const AudioObjectPropertyAddress *address, UInt32 qualifierSize, const void *qualifier,
                                UInt32 size, const void *data) {
#pragma unused(qualifierSize, qualifier)
    if (driver != gDriver) return kAudioHardwareBadObjectError;
    if (address == NULL || data == NULL) return kAudioHardwareIllegalOperationError;
    if (!HasProperty(driver, object, client, address)) return kAudioHardwareUnknownPropertyError;
    if (!Settable(object, address->mSelector)) return kAudioHardwareUnsupportedOperationError;
    switch (address->mSelector) {
        case kAudioDevicePropertyNominalSampleRate:
            if (size != sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
            return *(const Float64 *)data == kRate ? noErr : kAudioHardwareIllegalOperationError;
        case kAudioStreamPropertyVirtualFormat:
        case kAudioStreamPropertyPhysicalFormat: {
            if (size != sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
            const AudioStreamBasicDescription *wanted = data;
            return wanted->mSampleRate == kRate && wanted->mFormatID == kAudioFormatLinearPCM && wanted->mChannelsPerFrame == 1
                && wanted->mBitsPerChannel == 32 ? noErr : kAudioDeviceUnsupportedFormatError;
        }
        default: return noErr;
    }
}

// MARK: - Sound

static void TellRunningChanged(AudioObjectID device) {
    if (gHost == NULL) return;
    // Off this thread: the host may ask for the new value straight away.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
        AudioObjectPropertyAddress address = {kAudioDevicePropertyDeviceIsRunning, kAudioObjectPropertyScopeGlobal,
                                              kAudioObjectPropertyElementMain};
        gHost->PropertiesChanged(gHost, device, 1, &address);
    });
}

static OSStatus StartIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client) {
#pragma unused(client)
    if (driver != gDriver || (device != kMic && device != kFeed)) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    if (gRunning[0] + gRunning[1] == 0) {
        atomic_store(&gWrittenTo, 0);
        atomic_store(&gAnchor, mach_absolute_time());
    }
    bool first = gRunning[Slot(device)]++ == 0;
    pthread_mutex_unlock(&gLock);
    if (first) TellRunningChanged(device);
    return noErr;
}

static OSStatus StopIO(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client) {
#pragma unused(client)
    if (driver != gDriver || (device != kMic && device != kFeed)) return kAudioHardwareBadObjectError;
    pthread_mutex_lock(&gLock);
    bool last = false;
    if (gRunning[Slot(device)] > 0) last = --gRunning[Slot(device)] == 0;
    pthread_mutex_unlock(&gLock);
    if (last) TellRunningChanged(device);
    return noErr;
}

// Both ends work out the time from the same anchor, so a sample time means the same moment on each.
static OSStatus GetZeroTimeStamp(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client,
                                 Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed) {
#pragma unused(client)
    if (driver != gDriver || (device != kMic && device != kFeed)) return kAudioHardwareBadObjectError;
    UInt64 anchor = atomic_load(&gAnchor), now = mach_absolute_time();
    Float64 ticksPerRing = gTicksPerFrame * kRingFrames;
    UInt64 laps = now > anchor ? (UInt64)((Float64)(now - anchor) / ticksPerRing) : 0;
    *outSampleTime = (Float64)laps * kRingFrames;
    *outHostTime = anchor + (UInt64)((Float64)laps * ticksPerRing);
    *outSeed = 1;
    return noErr;
}

static OSStatus WillDoIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client, UInt32 operation,
                                  Boolean *outWillDo, Boolean *outInPlace) {
#pragma unused(client)
    if (driver != gDriver || (device != kMic && device != kFeed)) return kAudioHardwareBadObjectError;
    *outWillDo = device == kMic ? operation == kAudioServerPlugInIOOperationReadInput
                                : operation == kAudioServerPlugInIOOperationWriteMix;
    *outInPlace = true;
    return noErr;
}

static OSStatus EdgeOfIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, UInt32 client, UInt32 operation,
                                  UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle) {
#pragma unused(client, operation, frames, cycle)
    return driver == gDriver && (device == kMic || device == kFeed) ? noErr : kAudioHardwareBadObjectError;
}

static OSStatus DoIOOperation(AudioServerPlugInDriverRef driver, AudioObjectID device, AudioObjectID stream, UInt32 client,
                              UInt32 operation, UInt32 frames, const AudioServerPlugInIOCycleInfo *cycle, void *main,
                              void *secondary) {
#pragma unused(client, stream, secondary)
    if (driver != gDriver || main == NULL) return kAudioHardwareBadObjectError;
    if (device == kFeed && operation == kAudioServerPlugInIOOperationWriteMix) {
        const Float32 *in = main;
        SInt64 time = (SInt64)cycle->mOutputTime.mSampleTime;
        if (time < 0) return noErr;
        for (UInt32 index = 0; index < frames; index++) gRing[(UInt64)(time + index) % kRingFrames] = in[index];
        atomic_store(&gWrittenTo, time + frames);
    } else if (device == kMic && operation == kAudioServerPlugInIOOperationReadInput) {
        Float32 *out = main;
        SInt64 time = (SInt64)cycle->mInputTime.mSampleTime, newest = atomic_load(&gWrittenTo);
        for (UInt32 index = 0; index < frames; index++) {
            SInt64 at = time + index;
            // Outside what's been written there's only silence, never a leftover from a lap ago.
            bool fresh = at >= 0 && at < newest && at >= newest - kRingFrames;
            out[index] = fresh ? gRing[(UInt64)at % kRingFrames] : 0;
        }
    }
    return noErr;
}

static AudioServerPlugInDriverInterface gInterface = {
    NULL, QueryInterface, AddRef, ReleaseRef, Initialize, CreateDevice, DestroyDevice, ClientChange, ClientChange,
    ConfigurationChange, ConfigurationChange, HasProperty, IsPropertySettable, GetPropertyDataSize, GetPropertyData,
    SetPropertyData, StartIO, StopIO, GetZeroTimeStamp, WillDoIOOperation, EdgeOfIOOperation, DoIOOperation, EdgeOfIOOperation,
};

__attribute__((visibility("default")))
void *ReachMicrophone_Create(CFAllocatorRef allocator, CFUUIDRef type) {
#pragma unused(allocator)
    if (!CFEqual(type, kAudioServerPlugInTypeUUID)) return NULL;
    atomic_fetch_add(&gReferences, 1);
    return gDriver;
}
