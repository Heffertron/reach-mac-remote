// Loads the microphone driver the way Core Audio does and checks it, without installing anything.
// Build and run with Tools/test-microphone.sh.
#include <CoreAudio/AudioServerPlugIn.h>
#include <mach/mach_time.h>
#include <math.h>
#include <stdio.h>
#include <unistd.h>

void *ReachMicrophone_Create(CFAllocatorRef allocator, CFUUIDRef type);

static int failures = 0;
static void Check(const char *name, int passed) {
    printf("%s %s\n", passed ? "  ok  " : " FAIL ", name);
    if (!passed) failures++;
}

static int changes = 0;
static OSStatus Changed(AudioServerPlugInHostRef host, AudioObjectID object, UInt32 count, const AudioObjectPropertyAddress *list) {
    (void)host; (void)object; (void)count; (void)list;
    changes++;
    return noErr;
}

int main(void) {
    AudioServerPlugInDriverRef driver = ReachMicrophone_Create(NULL, kAudioServerPlugInTypeUUID);
    Check("factory refuses other types", ReachMicrophone_Create(NULL, IUnknownUUID) == NULL);
    void *queried = NULL;
    (*driver)->QueryInterface(driver, CFUUIDGetUUIDBytes(kAudioServerPlugInDriverInterfaceUUID), &queried);
    Check("interface", queried == driver);
    AudioServerPlugInHostInterface host = {.PropertiesChanged = Changed};
    Check("initialize", (*driver)->Initialize(driver, &host) == noErr);

    // Every property that says it exists must give exactly the size it promised, at every scope.
    AudioObjectPropertySelector selectors[] = {
        'bcls','clas','stdv','lnam','lmak','ownd','ctrl','dev#','uidd','box#','uidb','rsrc','uid ','muid','tran','akin','clkd',
        'livn','goin','dflt','sflt','ltnc','stm#','saft','nsrt','nsr#','hidn','ring','dch2','srnd','sact','sdir','term','schn',
        'sfmt','pft ','sfma','pfta'};
    AudioObjectPropertyScope scopes[] = {kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyScopeInput, kAudioObjectPropertyScopeOutput};
    int answered = 0, consistent = 1;
    for (AudioObjectID object = 1; object <= 5; object++)
        for (int s = 0; s < (int)(sizeof(selectors) / sizeof(*selectors)); s++)
            for (int c = 0; c < 3; c++) {
                AudioObjectPropertyAddress address = {selectors[s], scopes[c], 0};
                if (!(*driver)->HasProperty(driver, object, 0, &address)) continue;
                UInt32 size = 0, used = 0;
                char data[256];
                CFStringRef uid = CFSTR("com.chrishefferman.reach.microphone");
                OSStatus a = (*driver)->GetPropertyDataSize(driver, object, 0, &address, sizeof uid, &uid, &size);
                OSStatus b = (*driver)->GetPropertyData(driver, object, 0, &address, sizeof uid, &uid, size, &used, data);
                if (a || b || size != used || size > sizeof data) {
                    consistent = 0;
                    printf("       object %u property %.4s: %d %d %u %u\n", object, (char *)&selectors[s], a, b, size, used);
                }
                answered++;
            }
    printf("       %d answers\n", answered);
    Check("sizes match values", consistent && answered > 100);

    AudioObjectPropertyAddress hidden = {kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal, 0};
    UInt32 value = 9, used = 0;
    (*driver)->GetPropertyData(driver, 2, 0, &hidden, 0, NULL, 4, &used, &value);
    Check("microphone is visible", value == 0);
    (*driver)->GetPropertyData(driver, 4, 0, &hidden, 0, NULL, 4, &used, &value);
    Check("feed is hidden", value == 1);

    // A tone written to the feed has to come out of the microphone unchanged, across the end of the ring.
    (*driver)->StartIO(driver, 2, 1);
    (*driver)->StartIO(driver, 4, 2);
    Float32 in[512], out[512];
    int exact = 1, silentBefore = 1;
    AudioServerPlugInIOCycleInfo cycle = {0};
    cycle.mInputTime.mSampleTime = 0;
    (*driver)->DoIOOperation(driver, 2, 3, 1, kAudioServerPlugInIOOperationReadInput, 512, &cycle, out, NULL);
    for (int i = 0; i < 512; i++) if (out[i] != 0) silentBefore = 0;
    Check("silent until someone talks", silentBefore);
    for (long time = 0; time < 200000; time += 512) {
        for (int i = 0; i < 512; i++) in[i] = sinf((float)(time + i) * 0.05f);
        cycle.mOutputTime.mSampleTime = (Float64)time;
        (*driver)->DoIOOperation(driver, 4, 5, 2, kAudioServerPlugInIOOperationWriteMix, 512, &cycle, in, NULL);
        if (time >= 1024) {
            cycle.mInputTime.mSampleTime = (Float64)(time - 1024);
            (*driver)->DoIOOperation(driver, 2, 3, 1, kAudioServerPlugInIOOperationReadInput, 512, &cycle, out, NULL);
            for (int i = 0; i < 512; i++) if (fabsf(out[i] - sinf((float)(time - 1024 + i) * 0.05f)) > 1e-6f) exact = 0;
        }
    }
    Check("voice comes through exactly", exact);
    cycle.mInputTime.mSampleTime = 400000;
    (*driver)->DoIOOperation(driver, 2, 3, 1, kAudioServerPlugInIOOperationReadInput, 512, &cycle, out, NULL);
    int silentAfter = 1;
    for (int i = 0; i < 512; i++) if (out[i] != 0) silentAfter = 0;
    Check("silent again afterwards", silentAfter);

    // The two ends must keep the same time, and it has to move forward at 48 kHz.
    Float64 micSample, feedSample;
    UInt64 micHost, feedHost, seed;
    (*driver)->GetZeroTimeStamp(driver, 2, 1, &micSample, &micHost, &seed);
    usleep(720000);
    Float64 later;
    UInt64 laterHost;
    (*driver)->GetZeroTimeStamp(driver, 2, 1, &later, &laterHost, &seed);
    (*driver)->GetZeroTimeStamp(driver, 4, 2, &feedSample, &feedHost, &seed);
    mach_timebase_info_data_t base;
    mach_timebase_info(&base);
    double rate = (later - micSample) / ((double)(laterHost - micHost) * base.numer / base.denom / 1e9);
    printf("       clock runs at %.1f Hz\n", rate);
    Check("clock keeps time", fabs(rate - 48000) < 1);
    Check("both ends agree", feedSample == later && feedHost == laterHost);
    (*driver)->StopIO(driver, 2, 1);
    (*driver)->StopIO(driver, 4, 2);
    usleep(100000);
    Check("tells the Mac when it starts and stops", changes == 4);
    printf(failures ? "\n%d failed.\n" : "\nAll good.\n", failures);
    return failures != 0;
}
