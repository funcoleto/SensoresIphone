#include <CoreAudio/AudioServerPlugIn.h>
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach_time.h>
#include <os/log.h>
#include <sys/mman.h>
#include <fcntl.h>
#include <unistd.h>
#include <string.h>
#include <pthread.h>
#include <math.h>

#define kPlugInObjectID kAudioObjectPlugInObject
#define kDeviceObjectID 2
#define kStreamObjectID 3

#define kSampleRate 16000.0
#define kZeroTimeStampPeriod 512
#define kRingCapacity 32768

typedef struct {
    volatile uint32_t writeIndex;
    volatile uint32_t readIndex;
    float samples[kRingCapacity];
} SharedAudioRing;

static SharedAudioRing *gRing = NULL;
static AudioServerPlugInHostRef gHost = NULL;
static pthread_mutex_t gLock = PTHREAD_MUTEX_INITIALIZER;
static UInt32 gIOStarted = 0;
static UInt64 gStartTime = 0;
static Float64 gHostTicksPerFrame = 0.0;
static UInt64 gNumberTimeStamps = 0;
static UInt64 gAnchorHostTime = 0;
static Float64 gAnchorSampleTime = 0.0;

static void ensure_shm(void) {
    if (gRing) return;
    int fd = open("/tmp/sensores_mic_audio", O_CREAT | O_RDWR, 0666);
    if (fd >= 0) {
        ftruncate(fd, (off_t)sizeof(SharedAudioRing));
        void *ptr = mmap(NULL, sizeof(SharedAudioRing), PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
        if (ptr != MAP_FAILED) {
            gRing = (SharedAudioRing *)ptr;
        }
        close(fd);
    }
}

static void init_clock_rates(void) {
    struct mach_timebase_info timebase;
    mach_timebase_info(&timebase);
    Float64 hostClockFreq = (Float64)timebase.denom / (Float64)timebase.numer * 1000000000.0;
    gHostTicksPerFrame = hostClockFreq / kSampleRate;
}

static HRESULT STDMETHODCALLTYPE QueryInterface(void *inDriver, REFIID inUUID, LPVOID *outInterface) {
    CFUUIDRef requested = CFUUIDCreateFromUUIDBytes(NULL, inUUID);
    if (CFEqual(requested, kAudioServerPlugInDriverInterfaceUUID) || CFEqual(requested, IUnknownUUID)) {
        CFRelease(requested);
        *outInterface = inDriver;
        return kAudioHardwareNoError;
    }
    CFRelease(requested);
    *outInterface = NULL;
    return E_NOINTERFACE;
}

static ULONG STDMETHODCALLTYPE AddRef(void *inDriver) { return 1; }
static ULONG STDMETHODCALLTYPE Release(void *inDriver) { return 1; }

static OSStatus Initialize(AudioServerPlugInDriverRef inDriver, AudioServerPlugInHostRef inHost) {
    gHost = inHost;
    init_clock_rates();
    ensure_shm();
    return noErr;
}

static OSStatus CreateDevice(AudioServerPlugInDriverRef inDriver, CFDictionaryRef inDescription, const AudioServerPlugInClientInfo *inClientInfo, AudioObjectID *outDeviceObjectID) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus DestroyDevice(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID) {
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus AddDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo *inClientInfo) {
    return noErr;
}

static OSStatus RemoveDeviceClient(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, const AudioServerPlugInClientInfo *inClientInfo) {
    return noErr;
}

static OSStatus PerformDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void *inChangeInfo) {
    return noErr;
}

static OSStatus AbortDeviceConfigurationChange(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt64 inChangeAction, void *inChangeInfo) {
    return noErr;
}

static void fill_stream_format(AudioStreamBasicDescription *desc) {
    memset(desc, 0, sizeof(*desc));
    desc->mSampleRate = kSampleRate;
    desc->mFormatID = kAudioFormatLinearPCM;
    desc->mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked;
    desc->mBytesPerPacket = sizeof(Float32);
    desc->mFramesPerPacket = 1;
    desc->mBytesPerFrame = sizeof(Float32);
    desc->mChannelsPerFrame = 1;
    desc->mBitsPerChannel = 32;
}

static Boolean HasProperty(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress) {
    switch (inObjectID) {
        case kPlugInObjectID:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyManufacturer:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioPlugInPropertyDeviceList:
                case kAudioPlugInPropertyTranslateUIDToDevice:
                case kAudioPlugInPropertyResourceBundle:
                case kAudioObjectPropertyCustomPropertyInfoList:
                    return true;
                default:
                    return false;
            }
        case kDeviceObjectID:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyName:
                case kAudioObjectPropertyManufacturer:
                case kAudioObjectPropertyOwnedObjects:
                case kAudioObjectPropertyControlList:
                case kAudioObjectPropertyCustomPropertyInfoList:
                case kAudioDevicePropertyDeviceUID:
                case kAudioDevicePropertyModelUID:
                case kAudioDevicePropertyTransportType:
                case kAudioDevicePropertyRelatedDevices:
                case kAudioDevicePropertyClockDomain:
                case kAudioDevicePropertyDeviceIsAlive:
                case kAudioDevicePropertyDeviceIsRunning:
                case kAudioDevicePropertyDeviceCanBeDefaultDevice:
                case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                case kAudioDevicePropertyLatency:
                case kAudioDevicePropertyStreams:
                case kAudioDevicePropertySafetyOffset:
                case kAudioDevicePropertyNominalSampleRate:
                case kAudioDevicePropertyAvailableNominalSampleRates:
                case kAudioDevicePropertyIsHidden:
                case kAudioDevicePropertyPreferredChannelsForStereo:
                case kAudioDevicePropertyZeroTimeStampPeriod:
                case kAudioDevicePropertyClockAlgorithm:
                case kAudioDevicePropertyClockIsStable:
                    return true;
                default:
                    return false;
            }
        case kStreamObjectID:
            switch (inAddress->mSelector) {
                case kAudioObjectPropertyBaseClass:
                case kAudioObjectPropertyClass:
                case kAudioObjectPropertyOwner:
                case kAudioObjectPropertyCustomPropertyInfoList:
                case kAudioStreamPropertyIsActive:
                case kAudioStreamPropertyDirection:
                case kAudioStreamPropertyTerminalType:
                case kAudioStreamPropertyStartingChannel:
                case kAudioStreamPropertyLatency:
                case kAudioStreamPropertyVirtualFormat:
                case kAudioStreamPropertyPhysicalFormat:
                case kAudioStreamPropertyAvailableVirtualFormats:
                case kAudioStreamPropertyAvailablePhysicalFormats:
                    return true;
                default:
                    return false;
            }
        default:
            return false;
    }
}

static OSStatus IsPropertySettable(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, Boolean *outIsSettable) {
    if (inObjectID == kStreamObjectID &&
        (inAddress->mSelector == kAudioStreamPropertyVirtualFormat ||
         inAddress->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        *outIsSettable = true;
    } else if (inObjectID == kDeviceObjectID && inAddress->mSelector == kAudioDevicePropertyNominalSampleRate) {
        *outIsSettable = true;
    } else {
        *outIsSettable = false;
    }
    return noErr;
}

static OSStatus GetPropertyDataSize(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 *outDataSize) {
    *outDataSize = 0;

    if (inObjectID == kPlugInObjectID) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyOwner:
            case kAudioPlugInPropertyTranslateUIDToDevice:
            case kAudioPlugInPropertyDeviceList:
            case kAudioObjectPropertyOwnedObjects:
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            case kAudioObjectPropertyManufacturer:
            case kAudioPlugInPropertyResourceBundle:
                *outDataSize = sizeof(CFStringRef);
                return noErr;
            case kAudioObjectPropertyCustomPropertyInfoList:
                *outDataSize = 0;
                return noErr;
            default:
                os_log_error(OS_LOG_DEFAULT, "SensoresMic GetPropertyDataSize unknown plugin selector: 0x%x", (unsigned)inAddress->mSelector);
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (inObjectID == kDeviceObjectID) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyOwner:
            case kAudioDevicePropertyRelatedDevices:
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            case kAudioObjectPropertyName:
            case kAudioObjectPropertyManufacturer:
            case kAudioDevicePropertyDeviceUID:
            case kAudioDevicePropertyModelUID:
                *outDataSize = sizeof(CFStringRef);
                return noErr;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams:
                if (inAddress->mScope == kAudioObjectPropertyScopeOutput) {
                    *outDataSize = 0;
                } else {
                    *outDataSize = sizeof(AudioObjectID);
                }
                return noErr;
            case kAudioObjectPropertyControlList:
            case kAudioObjectPropertyCustomPropertyInfoList:
                *outDataSize = 0;
                return noErr;
            case kAudioDevicePropertyTransportType:
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyDeviceIsRunning:
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
            case kAudioDevicePropertyIsHidden:
            case kAudioDevicePropertyZeroTimeStampPeriod:
            case kAudioDevicePropertyClockAlgorithm:
            case kAudioDevicePropertyClockIsStable:
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioDevicePropertyNominalSampleRate:
                *outDataSize = sizeof(Float64);
                return noErr;
            case kAudioDevicePropertyAvailableNominalSampleRates:
                *outDataSize = sizeof(AudioValueRange);
                return noErr;
            case kAudioDevicePropertyPreferredChannelsForStereo:
                *outDataSize = 2 * sizeof(UInt32);
                return noErr;
            default:
                os_log_error(OS_LOG_DEFAULT, "SensoresMic GetPropertyDataSize unknown device selector: 0x%x scope: 0x%x", (unsigned)inAddress->mSelector, (unsigned)inAddress->mScope);
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (inObjectID == kStreamObjectID) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
            case kAudioObjectPropertyClass:
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyOwner:
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            case kAudioObjectPropertyCustomPropertyInfoList:
                *outDataSize = 0;
                return noErr;
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyTerminalType:
            case kAudioStreamPropertyStartingChannel:
            case kAudioStreamPropertyLatency:
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
                *outDataSize = sizeof(AudioStreamBasicDescription);
                return noErr;
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats:
                *outDataSize = sizeof(AudioStreamRangedDescription);
                return noErr;
            default:
                os_log_error(OS_LOG_DEFAULT, "SensoresMic GetPropertyDataSize unknown stream selector: 0x%x", (unsigned)inAddress->mSelector);
                return kAudioHardwareUnknownPropertyError;
        }
    }

    return kAudioHardwareBadObjectError;
}

static OSStatus GetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize, UInt32 *outDataSize, void *outData) {
    *outDataSize = 0;

    if (inObjectID == kPlugInObjectID) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID *)outData = kAudioObjectClassID;
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID *)outData = kAudioPlugInClassID;
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyOwner:
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                *(AudioObjectID *)outData = kAudioObjectUnknown;
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            case kAudioObjectPropertyManufacturer:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef *)outData = CFRetain(CFSTR("Sensores Iphone"));
                *outDataSize = sizeof(CFStringRef);
                return noErr;
            case kAudioPlugInPropertyResourceBundle:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef *)outData = CFRetain(CFSTR(""));
                *outDataSize = sizeof(CFStringRef);
                return noErr;
            case kAudioPlugInPropertyDeviceList:
            case kAudioObjectPropertyOwnedObjects:
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                *(AudioObjectID *)outData = kDeviceObjectID;
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            case kAudioPlugInPropertyTranslateUIDToDevice: {
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                if (inQualifierDataSize >= sizeof(CFStringRef) && inQualifierData != NULL) {
                    CFStringRef uid = *(const CFStringRef *)inQualifierData;
                    *(AudioObjectID *)outData = (uid && CFEqual(uid, CFSTR("SensoresIphoneMicUID"))) ? kDeviceObjectID : kAudioObjectUnknown;
                } else {
                    *(AudioObjectID *)outData = kAudioObjectUnknown;
                }
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            }
            case kAudioObjectPropertyCustomPropertyInfoList:
                *outDataSize = 0;
                return noErr;
            default:
                os_log_error(OS_LOG_DEFAULT, "SensoresMic GetPropertyData unknown plugin selector: 0x%x", (unsigned)inAddress->mSelector);
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (inObjectID == kDeviceObjectID) {
        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID *)outData = kAudioObjectClassID;
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID *)outData = kAudioDeviceClassID;
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyOwner:
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                *(AudioObjectID *)outData = kPlugInObjectID;
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            case kAudioObjectPropertyName:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef *)outData = CFRetain(CFSTR("Sensores iPhone Mic"));
                *outDataSize = sizeof(CFStringRef);
                return noErr;
            case kAudioObjectPropertyManufacturer:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef *)outData = CFRetain(CFSTR("Sensores Iphone"));
                *outDataSize = sizeof(CFStringRef);
                return noErr;
            case kAudioDevicePropertyDeviceUID:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef *)outData = CFRetain(CFSTR("SensoresIphoneMicUID"));
                *outDataSize = sizeof(CFStringRef);
                return noErr;
            case kAudioDevicePropertyModelUID:
                if (inDataSize < sizeof(CFStringRef)) return kAudioHardwareBadPropertySizeError;
                *(CFStringRef *)outData = CFRetain(CFSTR("SensoresIphoneMicModel"));
                *outDataSize = sizeof(CFStringRef);
                return noErr;
            case kAudioDevicePropertyRelatedDevices:
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                *(AudioObjectID *)outData = kDeviceObjectID;
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            case kAudioObjectPropertyOwnedObjects:
            case kAudioDevicePropertyStreams:
                if (inAddress->mScope == kAudioObjectPropertyScopeOutput) {
                    *outDataSize = 0;
                } else {
                    if (inDataSize < sizeof(AudioObjectID)) {
                        *outDataSize = 0;
                        return noErr;
                    }
                    *(AudioObjectID *)outData = kStreamObjectID;
                    *outDataSize = sizeof(AudioObjectID);
                }
                return noErr;
            case kAudioObjectPropertyControlList:
            case kAudioObjectPropertyCustomPropertyInfoList:
                *outDataSize = 0;
                return noErr;
            case kAudioDevicePropertyTransportType:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = kAudioDeviceTransportTypeVirtual;
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioDevicePropertyClockDomain:
            case kAudioDevicePropertyLatency:
            case kAudioDevicePropertySafetyOffset:
            case kAudioDevicePropertyIsHidden:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = 0;
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioDevicePropertyDeviceIsAlive:
            case kAudioDevicePropertyClockIsStable:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = 1;
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioDevicePropertyClockAlgorithm:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = kAudioDeviceClockAlgorithmSimpleIIR;
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioDevicePropertyDeviceIsRunning:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = gIOStarted ? 1 : 0;
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioDevicePropertyDeviceCanBeDefaultDevice:
            case kAudioDevicePropertyDeviceCanBeDefaultSystemDevice:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = (inAddress->mScope == kAudioObjectPropertyScopeInput) ? 1 : 0;
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioDevicePropertyNominalSampleRate:
                if (inDataSize < sizeof(Float64)) return kAudioHardwareBadPropertySizeError;
                *(Float64 *)outData = kSampleRate;
                *outDataSize = sizeof(Float64);
                return noErr;
            case kAudioDevicePropertyAvailableNominalSampleRates: {
                if (inDataSize < sizeof(AudioValueRange)) return kAudioHardwareBadPropertySizeError;
                AudioValueRange range = { kSampleRate, kSampleRate };
                *(AudioValueRange *)outData = range;
                *outDataSize = sizeof(AudioValueRange);
                return noErr;
            }
            case kAudioDevicePropertyPreferredChannelsForStereo:
                if (inDataSize < 2 * sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                ((UInt32 *)outData)[0] = 1;
                ((UInt32 *)outData)[1] = 1;
                *outDataSize = 2 * sizeof(UInt32);
                return noErr;
            case kAudioDevicePropertyZeroTimeStampPeriod:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = kZeroTimeStampPeriod;
                *outDataSize = sizeof(UInt32);
                return noErr;
            default:
                os_log_error(OS_LOG_DEFAULT, "SensoresMic GetPropertyData unknown device selector: 0x%x scope: 0x%x", (unsigned)inAddress->mSelector, (unsigned)inAddress->mScope);
                return kAudioHardwareUnknownPropertyError;
        }
    }

    if (inObjectID == kStreamObjectID) {
        AudioStreamBasicDescription desc;
        fill_stream_format(&desc);

        switch (inAddress->mSelector) {
            case kAudioObjectPropertyBaseClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID *)outData = kAudioObjectClassID;
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyClass:
                if (inDataSize < sizeof(AudioClassID)) return kAudioHardwareBadPropertySizeError;
                *(AudioClassID *)outData = kAudioStreamClassID;
                *outDataSize = sizeof(AudioClassID);
                return noErr;
            case kAudioObjectPropertyOwner:
                if (inDataSize < sizeof(AudioObjectID)) return kAudioHardwareBadPropertySizeError;
                *(AudioObjectID *)outData = kDeviceObjectID;
                *outDataSize = sizeof(AudioObjectID);
                return noErr;
            case kAudioObjectPropertyCustomPropertyInfoList:
                *outDataSize = 0;
                return noErr;
            case kAudioStreamPropertyIsActive:
            case kAudioStreamPropertyDirection:
            case kAudioStreamPropertyStartingChannel:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = 1;
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioStreamPropertyTerminalType:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = kAudioStreamTerminalTypeMicrophone;
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioStreamPropertyLatency:
                if (inDataSize < sizeof(UInt32)) return kAudioHardwareBadPropertySizeError;
                *(UInt32 *)outData = 0;
                *outDataSize = sizeof(UInt32);
                return noErr;
            case kAudioStreamPropertyVirtualFormat:
            case kAudioStreamPropertyPhysicalFormat:
                if (inDataSize < sizeof(AudioStreamBasicDescription)) return kAudioHardwareBadPropertySizeError;
                *(AudioStreamBasicDescription *)outData = desc;
                *outDataSize = sizeof(AudioStreamBasicDescription);
                return noErr;
            case kAudioStreamPropertyAvailableVirtualFormats:
            case kAudioStreamPropertyAvailablePhysicalFormats: {
                if (inDataSize < sizeof(AudioStreamRangedDescription)) return kAudioHardwareBadPropertySizeError;
                AudioStreamRangedDescription rdesc;
                memset(&rdesc, 0, sizeof(rdesc));
                rdesc.mFormat = desc;
                rdesc.mSampleRateRange.mMinimum = kSampleRate;
                rdesc.mSampleRateRange.mMaximum = kSampleRate;
                *(AudioStreamRangedDescription *)outData = rdesc;
                *outDataSize = sizeof(AudioStreamRangedDescription);
                return noErr;
            }
            default:
                os_log_error(OS_LOG_DEFAULT, "SensoresMic GetPropertyData unknown stream selector: 0x%x", (unsigned)inAddress->mSelector);
                return kAudioHardwareUnknownPropertyError;
        }
    }

    return kAudioHardwareBadObjectError;
}

static OSStatus SetPropertyData(AudioServerPlugInDriverRef inDriver, AudioObjectID inObjectID, pid_t inClientProcessID, const AudioObjectPropertyAddress *inAddress, UInt32 inQualifierDataSize, const void *inQualifierData, UInt32 inDataSize, const void *inData) {
    if (inObjectID == kDeviceObjectID && inAddress->mSelector == kAudioDevicePropertyNominalSampleRate && inDataSize == sizeof(Float64)) {
        Float64 rate = *(const Float64 *)inData;
        return (fabs(rate - kSampleRate) < 1.0) ? noErr : kAudioDeviceUnsupportedFormatError;
    }
    if (inObjectID == kStreamObjectID &&
        (inAddress->mSelector == kAudioStreamPropertyVirtualFormat ||
         inAddress->mSelector == kAudioStreamPropertyPhysicalFormat)) {
        return noErr;
    }
    return kAudioHardwareUnsupportedOperationError;
}

static OSStatus StartIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    pthread_mutex_lock(&gLock);
    gIOStarted++;
    if (gIOStarted == 1) {
        init_clock_rates();
        gStartTime = mach_absolute_time();
        gAnchorHostTime = gStartTime;
        gAnchorSampleTime = 0.0;
        gNumberTimeStamps = 0;
    }
    pthread_mutex_unlock(&gLock);
    return noErr;
}

static OSStatus StopIO(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID) {
    pthread_mutex_lock(&gLock);
    if (gIOStarted > 0) gIOStarted--;
    pthread_mutex_unlock(&gLock);
    return noErr;
}

static OSStatus GetZeroTimeStamp(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, Float64 *outSampleTime, UInt64 *outHostTime, UInt64 *outSeed) {
    pthread_mutex_lock(&gLock);
    UInt64 now = mach_absolute_time();
    Float64 hostTicksPerPeriod = gHostTicksPerFrame * (Float64)kZeroTimeStampPeriod;
    UInt64 nextPeriodHostTime = gAnchorHostTime + (UInt64)((Float64)(gNumberTimeStamps + 1) * hostTicksPerPeriod);
    if (now >= nextPeriodHostTime) {
        gNumberTimeStamps++;
    }
    *outSampleTime = (Float64)(gNumberTimeStamps * kZeroTimeStampPeriod);
    *outHostTime = gAnchorHostTime + (UInt64)((Float64)gNumberTimeStamps * hostTicksPerPeriod);
    *outSeed = 1;
    pthread_mutex_unlock(&gLock);
    return noErr;
}

static OSStatus WillDoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, Boolean *outWillDo, Boolean *outWillDoInPlace) {
    *outWillDo = (inOperationID == kAudioServerPlugInIOOperationReadInput);
    *outWillDoInPlace = true;
    return noErr;
}

static OSStatus BeginIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo) {
    return noErr;
}

static OSStatus DoIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, AudioObjectID inStreamObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo, void *ioMainBuffer, void *ioSecondaryBuffer) {
    if (inOperationID == kAudioServerPlugInIOOperationReadInput && ioMainBuffer) {
        float *out = (float *)ioMainBuffer;
        ensure_shm();
        if (gRing) {
            uint32_t w = gRing->writeIndex;
            uint32_t r = gRing->readIndex;
            for (UInt32 i = 0; i < inIOBufferFrameSize; i++) {
                if (r != w) {
                    out[i] = gRing->samples[r % kRingCapacity];
                    r++;
                } else {
                    out[i] = 0.0f;
                }
            }
            gRing->readIndex = r;
        } else {
            memset(out, 0, inIOBufferFrameSize * sizeof(float));
        }
    }
    return noErr;
}

static OSStatus EndIOOperation(AudioServerPlugInDriverRef inDriver, AudioObjectID inDeviceObjectID, UInt32 inClientID, UInt32 inOperationID, UInt32 inIOBufferFrameSize, const AudioServerPlugInIOCycleInfo *inIOCycleInfo) {
    return noErr;
}

static AudioServerPlugInDriverInterface gInterface = {
    NULL,
    QueryInterface,
    AddRef,
    Release,
    Initialize,
    CreateDevice,
    DestroyDevice,
    AddDeviceClient,
    RemoveDeviceClient,
    PerformDeviceConfigurationChange,
    AbortDeviceConfigurationChange,
    HasProperty,
    IsPropertySettable,
    GetPropertyDataSize,
    GetPropertyData,
    SetPropertyData,
    StartIO,
    StopIO,
    GetZeroTimeStamp,
    WillDoIOOperation,
    BeginIOOperation,
    DoIOOperation,
    EndIOOperation
};

static AudioServerPlugInDriverInterface *gInterfacePtr = &gInterface;

__attribute__((visibility("default")))
void *SensoresMicFactory(CFAllocatorRef allocator, CFUUIDRef typeID) {
    if (CFEqual(typeID, kAudioServerPlugInTypeUUID)) {
        return &gInterfacePtr;
    }
    return NULL;
}
