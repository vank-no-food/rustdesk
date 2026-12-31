#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <CoreAudio/CoreAudio.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>
#import <IOKit/hidsystem/IOHIDLib.h>
#import <IOSurface/IOSurface.h>
#if __has_include(<ScreenCaptureKit/ScreenCaptureKit.h>)
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#define RUSTDESK_HAS_SCREENCAPTUREKIT 1
#endif
#include <Security/Authorization.h>
#include <Security/AuthorizationTags.h>

#include <CoreGraphics/CoreGraphics.h>
#include <atomic>
#include <memory>
#include <vector>
#include <map>
#include <set>
#include <mutex>
#include <string>

static NSString * const kRustDeskLocalOnlyOverlayTitle = @"RustDeskLocalOnlyOverlay";
static CFStringRef const kRustDeskLocalOverlayChangedNotification =
    CFSTR("com.carriez.rustdesk.localOverlayChanged");

static void PostLocalOverlayChangedNotification() {
    CFNotificationCenterPostNotification(
        CFNotificationCenterGetDistributedCenter(),
        kRustDeskLocalOverlayChangedNotification,
        NULL,
        NULL,
        true
    );
}

extern "C" bool CanUseNewApiForScreenCaptureCheck() {
    #ifdef NO_InputMonitoringAuthStatus
    return false;
    #else
    NSOperatingSystemVersion version = [[NSProcessInfo processInfo] operatingSystemVersion];
    return version.majorVersion >= 11;
    #endif
}

extern "C" uint32_t majorVersion() {
    NSOperatingSystemVersion version = [[NSProcessInfo processInfo] operatingSystemVersion];
    return version.majorVersion;
}

extern "C" bool IsCanScreenRecording(bool prompt) {
    #ifdef NO_InputMonitoringAuthStatus
    return false;
    #else
    bool res = CGPreflightScreenCaptureAccess();
    if (!res && prompt) {
        CGRequestScreenCaptureAccess();
    }
    return res;
    #endif
}


// https://github.com/codebytere/node-mac-permissions/blob/main/permissions.mm

extern "C" bool InputMonitoringAuthStatus(bool prompt) {
    #ifdef NO_InputMonitoringAuthStatus
    return true;
    #else
    if (floor(NSAppKitVersionNumber) >= NSAppKitVersionNumber10_15) {
        IOHIDAccessType theType = IOHIDCheckAccess(kIOHIDRequestTypeListenEvent);
        NSLog(@"IOHIDCheckAccess = %d, kIOHIDAccessTypeGranted = %d", theType, kIOHIDAccessTypeGranted);
        switch (theType) {
            case kIOHIDAccessTypeGranted:
                return true;
                break;
            case kIOHIDAccessTypeDenied: {
                if (prompt) {
                    NSString *urlString = @"x-apple.systempreferences:com.apple.preference.security?Privacy_ListenEvent";
                    [[NSWorkspace sharedWorkspace] openURL:[NSURL URLWithString:urlString]];
                }
                break;
            }
            case kIOHIDAccessTypeUnknown: {
                if (prompt) {
                    bool result = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent);
                    NSLog(@"IOHIDRequestAccess result = %d", result);
                }
                break;
            }
            default:
                break;
        }
    } else {
        return true;
    }
    return false;
    #endif
}

extern "C" bool Elevate(char* process, char** args) {
    AuthorizationRef authRef;
    OSStatus status;

    status = AuthorizationCreate(NULL, kAuthorizationEmptyEnvironment,
                                kAuthorizationFlagDefaults, &authRef);
    if (status != errAuthorizationSuccess) {
        printf("Failed to create AuthorizationRef\n");
        return false;
    }

    AuthorizationItem authItem = {kAuthorizationRightExecute, 0, NULL, 0};
    AuthorizationRights authRights = {1, &authItem};
    AuthorizationFlags flags = kAuthorizationFlagDefaults |
                                kAuthorizationFlagInteractionAllowed |
                                kAuthorizationFlagPreAuthorize |
                                kAuthorizationFlagExtendRights;
    status = AuthorizationCopyRights(authRef, &authRights, kAuthorizationEmptyEnvironment, flags, NULL);
    if (status != errAuthorizationSuccess) {
        printf("Failed to authorize\n");
        return false;
    }

    if (process != NULL) {
        FILE *pipe = NULL;
        status = AuthorizationExecuteWithPrivileges(authRef, process, kAuthorizationFlagDefaults, args, &pipe);
        if (status != errAuthorizationSuccess) {
            printf("Failed to run as root\n");
            AuthorizationFree(authRef, kAuthorizationFlagDefaults);
            return false;
        }
    }

    AuthorizationFree(authRef, kAuthorizationFlagDefaults);
    return true;
}

extern "C" bool MacCheckAdminAuthorization() {
    return Elevate(NULL, NULL);
}

// https://gist.github.com/briankc/025415e25900750f402235dbf1b74e42
extern "C" float BackingScaleFactor(uint32_t display) {
    @autoreleasepool {
        NSArray<NSScreen *> *screens = [NSScreen screens];
        for (NSScreen *screen in screens) {
            NSDictionary *deviceDescription = [screen deviceDescription];
            NSNumber *screenNumber = [deviceDescription objectForKey:@"NSScreenNumber"];
            CGDirectDisplayID screenDisplayID = [screenNumber unsignedIntValue];
            if (screenDisplayID == display) {
                return [screen backingScaleFactor];
            }
        }
        return 1;
    }
}

// https://github.com/jhford/screenresolution/blob/master/cg_utils.c
// https://github.com/jdoupe/screenres/blob/master/setgetscreen.m

size_t bitDepth(CGDisplayModeRef mode) {
    size_t depth = 0;
    // Deprecated, same display same bpp? 
    // https://stackoverflow.com/questions/8210824/how-to-avoid-cgdisplaymodecopypixelencoding-to-get-bpp
    // https://github.com/libsdl-org/SDL/pull/6628
	CFStringRef pixelEncoding = CGDisplayModeCopyPixelEncoding(mode);	
    // my numerical representation for kIO16BitFloatPixels and kIO32bitFloatPixels	
    // are made up and possibly non-sensical	
    if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO32BitFloatPixels), kCFCompareCaseInsensitive)) {	
        depth = 96;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO64BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 64;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO16BitFloatPixels), kCFCompareCaseInsensitive)) {	
        depth = 48;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(IO32BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 32;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(kIO30BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 30;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(IO16BitDirectPixels), kCFCompareCaseInsensitive)) {	
        depth = 16;	
    } else if (kCFCompareEqualTo == CFStringCompare(pixelEncoding, CFSTR(IO8BitIndexedPixels), kCFCompareCaseInsensitive)) {	
        depth = 8;	
    }	
    CFRelease(pixelEncoding);	
    return depth;	
}

static bool isHiDPIMode(CGDisplayModeRef mode) {
    // Check if the mode is HiDPI by comparing pixel width to width
    // If pixel width is greater than width, it's a HiDPI mode
    return CGDisplayModeGetPixelWidth(mode) > CGDisplayModeGetWidth(mode);
}

CFArrayRef getAllModes(CGDirectDisplayID display) {
    // Create options dictionary to include HiDPI modes
    CFMutableDictionaryRef options = CFDictionaryCreateMutable(
        kCFAllocatorDefault,
        0,
        &kCFTypeDictionaryKeyCallBacks,
        &kCFTypeDictionaryValueCallBacks);
    // Include HiDPI modes
    CFDictionarySetValue(options, kCGDisplayShowDuplicateLowResolutionModes, kCFBooleanTrue);
    CFArrayRef allModes = CGDisplayCopyAllDisplayModes(display, options);
    CFRelease(options);
    return allModes;
}

extern "C" bool MacVirtualDisplayIsVirtual(uint32_t display_id);
extern "C" bool MacVirtualDisplayGetSize(uint32_t display_id, uint32_t *width, uint32_t *height);
extern "C" bool MacVirtualDisplaySetMode(uint32_t display_id, uint32_t width, uint32_t height, bool hidpi);

static const uint32_t kVirtualDisplayPresetModes[][2] = {
    {3840, 2160},
    {2560, 1600},
    {2560, 1440},
    {1920, 1200},
    {1920, 1080},
    {1600, 900},
    {1440, 900},
    {1280, 800},
    {1280, 720},
};
static const uint32_t kVirtualDisplayPresetModeCount =
    sizeof(kVirtualDisplayPresetModes) / sizeof(kVirtualDisplayPresetModes[0]);

extern "C" bool MacGetModeNum(CGDirectDisplayID display, uint32_t *numModes) {
    if (MacVirtualDisplayIsVirtual(display)) {
        *numModes = kVirtualDisplayPresetModeCount + 1;
        return true;
    }
    CFArrayRef allModes = getAllModes(display);
    if (allModes == NULL) {
        return false;
    }
    *numModes = CFArrayGetCount(allModes);
    CFRelease(allModes);
    return true;
}

extern "C" bool MacGetModes(CGDirectDisplayID display, uint32_t *widths, uint32_t *heights, bool *hidpis, uint32_t max, uint32_t *numModes) {
    if (MacVirtualDisplayIsVirtual(display)) {
        uint32_t curW = 0, curH = 0;
        bool hasCur = MacVirtualDisplayGetSize(display, &curW, &curH);
        uint32_t realNum = 0;
        bool curIncluded = false;
        for (uint32_t i = 0; i < kVirtualDisplayPresetModeCount && realNum < max; i++) {
            uint32_t pw = kVirtualDisplayPresetModes[i][0];
            uint32_t ph = kVirtualDisplayPresetModes[i][1];
            if (hasCur && pw == curW && ph == curH) {
                curIncluded = true;
            }
            widths[realNum] = pw;
            heights[realNum] = ph;
            hidpis[realNum] = true;
            realNum++;
        }
        if (hasCur && !curIncluded && curW > 0 && curH > 0 && realNum < max) {
            widths[realNum] = curW;
            heights[realNum] = curH;
            hidpis[realNum] = true;
            realNum++;
        }
        *numModes = realNum;
        return true;
    }
    CGDisplayModeRef currentMode = CGDisplayCopyDisplayMode(display);
    if (currentMode == NULL) {
        return false;
    }
    CFArrayRef allModes = getAllModes(display);
    if (allModes == NULL) {
        CGDisplayModeRelease(currentMode);
        return false;
    }
    uint32_t allModeCount = CFArrayGetCount(allModes);
    uint32_t realNum = 0;
    for (uint32_t i = 0; i < allModeCount && realNum < max; i++) {
        CGDisplayModeRef mode = (CGDisplayModeRef)CFArrayGetValueAtIndex(allModes, i);
        if (CGDisplayModeGetRefreshRate(currentMode) == CGDisplayModeGetRefreshRate(mode) &&
            bitDepth(currentMode) == bitDepth(mode)) {
            widths[realNum] = (uint32_t)CGDisplayModeGetWidth(mode);
            heights[realNum] = (uint32_t)CGDisplayModeGetHeight(mode);
            hidpis[realNum] = isHiDPIMode(mode);
            realNum++;
        }
    }
    *numModes = realNum;
    CGDisplayModeRelease(currentMode);
    CFRelease(allModes);
    return true;
}

extern "C" bool MacGetMode(CGDirectDisplayID display, uint32_t *width, uint32_t *height) {
    if (MacVirtualDisplayIsVirtual(display)) {
        if (MacVirtualDisplayGetSize(display, width, height) && *width > 0 && *height > 0) {
            return true;
        }
        CGRect bounds = CGDisplayBounds(display);
        if (bounds.size.width > 0 && bounds.size.height > 0) {
            *width = (uint32_t)bounds.size.width;
            *height = (uint32_t)bounds.size.height;
            return true;
        }
    }
    CGDisplayModeRef mode = CGDisplayCopyDisplayMode(display);
    if (mode == NULL) {
        return false;
    }
    *width = (uint32_t)CGDisplayModeGetWidth(mode);
    *height = (uint32_t)CGDisplayModeGetHeight(mode);
    CGDisplayModeRelease(mode);
    return true;
}

static bool setDisplayToMode(CGDirectDisplayID display, CGDisplayModeRef mode) {
    CGError rc;
    CGDisplayConfigRef config;
    rc = CGBeginDisplayConfiguration(&config);
    if (rc != kCGErrorSuccess) {
        return false;
    }
    rc = CGConfigureDisplayWithDisplayMode(config, display, mode, NULL);
    if (rc != kCGErrorSuccess) {
        return false;
    }
    rc = CGCompleteDisplayConfiguration(config, kCGConfigureForSession);
    if (rc != kCGErrorSuccess) {
        return false;
    }
    return true;
}

// Set the display to a specific mode based on width and height.
// Returns true if the display mode was successfully changed, false otherwise.
// If no such mode is available, it will not change the display mode.
//
// If `tryHiDPI` is true, it will try to set the display to a HiDPI mode if available.
// If no HiDPI mode is available, it will fall back to a non-HiDPI mode with the same resolution.
// If `tryHiDPI` is false, it sets the display to the first mode with the same resolution, no matter if it's HiDPI or not.
extern "C" bool MacSetMode(CGDirectDisplayID display, uint32_t width, uint32_t height, bool tryHiDPI)
{
    if (MacVirtualDisplayIsVirtual(display)) {
        return MacVirtualDisplaySetMode(display, width, height, tryHiDPI);
    }
    bool ret = false;
    CGDisplayModeRef currentMode = CGDisplayCopyDisplayMode(display);
    if (currentMode == NULL) {
        return ret;
    }
    CFArrayRef allModes = getAllModes(display);

    if (allModes == NULL) {
        CGDisplayModeRelease(currentMode);
        return ret;
    }
    int numModes = CFArrayGetCount(allModes);
    CGDisplayModeRef preferredHiDPIMode = NULL;
    CGDisplayModeRef fallbackMode = NULL;
    for (int i = 0; i < numModes; i++) {
        CGDisplayModeRef mode = (CGDisplayModeRef)CFArrayGetValueAtIndex(allModes, i);
        if (width == CGDisplayModeGetWidth(mode) &&
            height == CGDisplayModeGetHeight(mode) && 
            CGDisplayModeGetRefreshRate(currentMode) == CGDisplayModeGetRefreshRate(mode) &&
            bitDepth(currentMode) == bitDepth(mode)) {

            if (isHiDPIMode(mode)) {
                preferredHiDPIMode = mode;
                break;
            } else {
                fallbackMode = mode;
                if (!tryHiDPI) {
                    break;
                }
            }
        }
    }

    if (preferredHiDPIMode) {
        ret = setDisplayToMode(display, preferredHiDPIMode);
    } else if (fallbackMode) {
        ret = setDisplayToMode(display, fallbackMode);
    }

    CGDisplayModeRelease(currentMode);
    CFRelease(allModes);
    return ret;
}

static CFMachPortRef g_eventTap = NULL;
static CFRunLoopSourceRef g_runLoopSource = NULL;
static std::mutex g_privacyModeMutex;
static bool g_privacyModeActive = false;

// Flag to request asynchronous shutdown of privacy mode.
// This is set by DisplayReconfigurationCallback when an error occurs, instead of calling
// TurnOffPrivacyModeInternal() directly from within the callback. This avoids potential
// issues with unregistering a callback from within itself, which is not explicitly
// guaranteed to be safe by Apple documentation.
static bool g_privacyModeShutdownRequested = false;

// Timestamp of the last display reconfiguration event (in milliseconds).
// Used for debouncing rapid successive changes (e.g., multiple resolution changes).
static uint64_t g_lastReconfigTimestamp = 0;

// Flag indicating whether a delayed blackout reapplication is already scheduled.
// Prevents multiple concurrent delayed tasks from being created.
static bool g_blackoutReapplicationScheduled = false;

// Use CFStringRef (UUID) as key instead of CGDirectDisplayID for stability across reconnections
// CGDirectDisplayID can change when displays are reconnected, but UUID remains stable
static std::map<std::string, std::vector<CGGammaValue>> g_originalGammas;

// The event source user data value used by enigo library for injected events.
// This allows us to distinguish remote input (which should be allowed) from local physical input.
// See: libs/enigo/src/macos/macos_impl.rs - ENIGO_INPUT_EXTRA_VALUE
static const int64_t ENIGO_INPUT_EXTRA_VALUE = 100;

// Duration in milliseconds to monitor and enforce blackout after display reconfiguration.
// macOS may restore default gamma (via ColorSync) at unpredictable times after display changes,
// so we need to actively monitor and reapply blackout during this period.
static const int64_t DISPLAY_RECONFIG_MONITOR_DURATION_MS = 5000;

// Interval in milliseconds between gamma checks during the monitoring period.
static const int64_t GAMMA_CHECK_INTERVAL_MS = 200;

// Helper function to get UUID string from DisplayID
static std::string GetDisplayUUID(CGDirectDisplayID displayId) {
    CFUUIDRef uuid = CGDisplayCreateUUIDFromDisplayID(displayId);
    if (uuid == NULL) {
        return "";
    }
    CFStringRef uuidStr = CFUUIDCreateString(kCFAllocatorDefault, uuid);
    CFRelease(uuid);
    if (uuidStr == NULL) {
        return "";
    }
    char buffer[128];
    if (CFStringGetCString(uuidStr, buffer, sizeof(buffer), kCFStringEncodingUTF8)) {
        CFRelease(uuidStr);
        return std::string(buffer);
    }
    CFRelease(uuidStr);
    return "";
}

// Helper function to find DisplayID by UUID from current online displays
static CGDirectDisplayID FindDisplayIdByUUID(const std::string& targetUuid) {
    uint32_t count = 0;
    CGGetOnlineDisplayList(0, NULL, &count);
    if (count == 0) return kCGNullDirectDisplay;
    
    std::vector<CGDirectDisplayID> displays(count);
    CGGetOnlineDisplayList(count, displays.data(), &count);
    
    for (uint32_t i = 0; i < count; i++) {
        std::string uuid = GetDisplayUUID(displays[i]);
        if (uuid == targetUuid) {
            return displays[i];
        }
    }
    return kCGNullDirectDisplay;
}

// Helper function to restore gamma values for all displays in g_originalGammas.
// Returns true if all displays were restored successfully, false if any failed.
// Note: This function does NOT clear g_originalGammas - caller should do that if needed.
static bool RestoreAllGammas() {
    bool allSuccess = true;
    for (auto const& [uuid, gamma] : g_originalGammas) {
        CGDirectDisplayID d = FindDisplayIdByUUID(uuid);
        if (d == kCGNullDirectDisplay) {
            NSLog(@"Display with UUID %s no longer online, skipping gamma restore", uuid.c_str());
            continue;
        }
        
        uint32_t sampleCount = gamma.size() / 3;
        if (sampleCount > 0) {
            const CGGammaValue* red = gamma.data();
            const CGGammaValue* green = red + sampleCount;
            const CGGammaValue* blue = green + sampleCount;
            CGError error = CGSetDisplayTransferByTable(d, sampleCount, red, green, blue);
            if (error != kCGErrorSuccess) {
                NSLog(@"Failed to restore gamma for display (ID: %u, UUID: %s, error: %d)", (unsigned)d, uuid.c_str(), error);
                allSuccess = false;
            }
        }
    }
    return allSuccess;
}

// Helper function to apply blackout to a single display
static bool ApplyBlackoutToDisplay(CGDirectDisplayID display) {
    uint32_t capacity = CGDisplayGammaTableCapacity(display);
    if (capacity > 0) {
        std::vector<CGGammaValue> zeros(capacity, 0.0f);
        CGError error = CGSetDisplayTransferByTable(display, capacity, zeros.data(), zeros.data(), zeros.data());
        if (error != kCGErrorSuccess) {
            NSLog(@"ApplyBlackoutToDisplay: Failed to set gamma for display %u (error %d)", (unsigned)display, error);
            return false;
        }
        return true;
    }
    NSLog(@"ApplyBlackoutToDisplay: Display %u has zero gamma table capacity, blackout not supported", (unsigned)display);
    return false;
}

struct SavedAudioMute {
    AudioDeviceID deviceId;
    AudioObjectPropertyElement element;
    UInt32 wasMuted;
};

static std::mutex g_privacyAudioMutex;
static std::vector<SavedAudioMute> g_privacySavedMutes;

extern "C" bool MacPrivacyMuteOutput() {
    std::lock_guard<std::mutex> lock(g_privacyAudioMutex);
    if (!g_privacySavedMutes.empty()) {
        return true;
    }
    AudioObjectPropertyAddress devicesAddr = {
        kAudioHardwarePropertyDevices,
        kAudioObjectPropertyScopeGlobal,
        kAudioObjectPropertyElementMain
    };
    UInt32 dataSize = 0;
    if (AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &devicesAddr, 0, NULL, &dataSize) != noErr ||
        dataSize == 0) {
        return false;
    }
    UInt32 deviceCount = dataSize / sizeof(AudioDeviceID);
    std::vector<AudioDeviceID> devices(deviceCount);
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &devicesAddr, 0, NULL, &dataSize, devices.data()) != noErr) {
        return false;
    }
    for (AudioDeviceID dev : devices) {
        AudioObjectPropertyAddress streamsAddr = {
            kAudioDevicePropertyStreams,
            kAudioDevicePropertyScopeOutput,
            kAudioObjectPropertyElementMain
        };
        UInt32 streamSize = 0;
        if (AudioObjectGetPropertyDataSize(dev, &streamsAddr, 0, NULL, &streamSize) != noErr || streamSize == 0) {
            continue;
        }
        const AudioObjectPropertyElement candidates[3] = {
            kAudioObjectPropertyElementMain, 1, 2
        };
        bool mutedMaster = false;
        for (int idx = 0; idx < 3; idx++) {
            if (idx > 0 && mutedMaster) {
                break;
            }
            AudioObjectPropertyAddress muteAddr = {
                kAudioDevicePropertyMute,
                kAudioDevicePropertyScopeOutput,
                candidates[idx]
            };
            if (!AudioObjectHasProperty(dev, &muteAddr)) {
                continue;
            }
            Boolean settable = false;
            if (AudioObjectIsPropertySettable(dev, &muteAddr, &settable) != noErr || !settable) {
                continue;
            }
            UInt32 wasMuted = 0;
            UInt32 sz = sizeof(wasMuted);
            if (AudioObjectGetPropertyData(dev, &muteAddr, 0, NULL, &sz, &wasMuted) != noErr) {
                continue;
            }
            g_privacySavedMutes.push_back({dev, candidates[idx], wasMuted});
            if (wasMuted == 0) {
                UInt32 muteVal = 1;
                AudioObjectSetPropertyData(dev, &muteAddr, 0, NULL, sizeof(muteVal), &muteVal);
            }
            if (idx == 0) {
                mutedMaster = true;
            }
        }
    }
    return true;
}

extern "C" void MacPrivacyRestoreOutput() {
    std::lock_guard<std::mutex> lock(g_privacyAudioMutex);
    for (const auto &entry : g_privacySavedMutes) {
        if (entry.wasMuted == 0) {
            AudioObjectPropertyAddress muteAddr = {
                kAudioDevicePropertyMute,
                kAudioDevicePropertyScopeOutput,
                entry.element
            };
            UInt32 unmuteVal = 0;
            AudioObjectSetPropertyData(entry.deviceId, &muteAddr, 0, NULL, sizeof(unmuteVal), &unmuteVal);
        }
    }
    g_privacySavedMutes.clear();
}

// Forward declaration - defined later in the file
// Must be called while holding g_privacyModeMutex
static bool TurnOffPrivacyModeInternal();

extern "C" void rust_macos_on_local_privacy_exit(bool force_disconnect);

static bool g_privacyUsingImageOverlay = false;
static bool g_privacyCustomFitCover = true;
static NSImage *g_privacyCustomImage = nil;
static NSMutableArray<NSWindow *> *g_privacyImageWindows = nil;

@interface RustDeskPrivacyImageView : NSView
@property (nonatomic, retain) NSImage *overlayImage;
@property (nonatomic, assign) BOOL fitCover;
@end

@implementation RustDeskPrivacyImageView
- (void)dealloc {
    [_overlayImage release];
    [super dealloc];
}

- (BOOL)isOpaque {
    return YES;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor blackColor] setFill];
    NSRectFill(self.bounds);
    if (!self.overlayImage) {
        return;
    }
    NSSize imgSize = self.overlayImage.size;
    NSSize viewSize = self.bounds.size;
    if (imgSize.width <= 0 || imgSize.height <= 0 || viewSize.width <= 0 || viewSize.height <= 0) {
        return;
    }
    CGFloat scaleX = viewSize.width / imgSize.width;
    CGFloat scaleY = viewSize.height / imgSize.height;
    CGFloat scale = self.fitCover ? fmax(scaleX, scaleY) : fmin(scaleX, scaleY);
    CGFloat drawW = imgSize.width * scale;
    CGFloat drawH = imgSize.height * scale;
    NSRect dstRect = NSMakeRect(
        (viewSize.width - drawW) * 0.5,
        (viewSize.height - drawH) * 0.5,
        drawW,
        drawH
    );
    [self.overlayImage drawInRect:dstRect
                         fromRect:NSZeroRect
                        operation:NSCompositingOperationSourceOver
                         fraction:1.0];
}
@end

static void ClosePrivacyImageWindowsOnMainThread() {
    void (^block)(void) = ^{
        if (g_privacyImageWindows) {
            for (NSWindow *win in g_privacyImageWindows) {
                [win orderOut:nil];
                [win close];
            }
            [g_privacyImageWindows removeAllObjects];
        }
        PostLocalOverlayChangedNotification();
    };
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
}

static bool ShowPrivacyImageWindowsOnMainThread(NSImage *image, bool fitCover) {
    __block bool ok = false;
    void (^block)(void) = ^{
        if (!g_privacyImageWindows) {
            g_privacyImageWindows = [[NSMutableArray alloc] init];
        }
        for (NSWindow *win in g_privacyImageWindows) {
            [win orderOut:nil];
            [win close];
        }
        [g_privacyImageWindows removeAllObjects];

        NSArray<NSScreen *> *screens = [NSScreen screens];
        if (!screens || screens.count == 0) {
            return;
        }
        for (NSScreen *screen in screens) {
            NSRect frame = screen.frame;
            NSWindow *win = [[NSWindow alloc] initWithContentRect:frame
                                                        styleMask:NSWindowStyleMaskBorderless
                                                          backing:NSBackingStoreBuffered
                                                            defer:NO];
            [win setReleasedWhenClosed:NO];
            [win setTitle:kRustDeskLocalOnlyOverlayTitle];
            [win setLevel:(NSWindowLevel)CGShieldingWindowLevel()];
            [win setOpaque:YES];
            [win setBackgroundColor:[NSColor blackColor]];
            [win setHasShadow:NO];
            [win setIgnoresMouseEvents:YES];
            [win setSharingType:NSWindowSharingNone];
            [win setCollectionBehavior:(NSWindowCollectionBehaviorCanJoinAllSpaces |
                                        NSWindowCollectionBehaviorFullScreenAuxiliary |
                                        NSWindowCollectionBehaviorStationary)];
            RustDeskPrivacyImageView *view =
                [[RustDeskPrivacyImageView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
            view.overlayImage = image;
            view.fitCover = fitCover ? YES : NO;
            [win setContentView:view];
            [view release];
            [win setFrame:frame display:YES];
            [win orderFrontRegardless];
            [g_privacyImageWindows addObject:win];
            [win release];
        }
        ok = (g_privacyImageWindows.count > 0);
        PostLocalOverlayChangedNotification();
    };
    if ([NSThread isMainThread]) {
        block();
    } else {
        dispatch_sync(dispatch_get_main_queue(), block);
    }
    return ok;
}

// Helper function to schedule asynchronous shutdown of privacy mode.
// This is called from DisplayReconfigurationCallback when an error occurs,
// instead of calling TurnOffPrivacyModeInternal() directly. This avoids
// potential issues with unregistering a callback from within itself.
// Note: This function should be called while holding g_privacyModeMutex.
static void ScheduleAsyncPrivacyModeShutdown(const char* reason) {
    if (g_privacyModeShutdownRequested) {
        // Already requested, no need to schedule again
        return;
    }
    g_privacyModeShutdownRequested = true;
    NSLog(@"Privacy mode shutdown requested: %s", reason);
    
    // Schedule the actual shutdown on the main queue asynchronously
    // This ensures we're outside the callback when we unregister it
    dispatch_async(dispatch_get_main_queue(), ^{
        std::lock_guard<std::mutex> lock(g_privacyModeMutex);
        if (g_privacyModeShutdownRequested && g_privacyModeActive) {
            NSLog(@"Executing deferred privacy mode shutdown");
            TurnOffPrivacyModeInternal();
        }
        g_privacyModeShutdownRequested = false;
    });
}

// Helper function to apply blackout to all online displays.
// Must be called while holding g_privacyModeMutex.
static void ApplyBlackoutToAllDisplays() {
    uint32_t onlineCount = 0;
    CGGetOnlineDisplayList(0, NULL, &onlineCount);
    std::vector<CGDirectDisplayID> onlineDisplays(onlineCount);
    CGGetOnlineDisplayList(onlineCount, onlineDisplays.data(), &onlineCount);
    
    for (uint32_t i = 0; i < onlineCount; i++) {
        ApplyBlackoutToDisplay(onlineDisplays[i]);
    }
}

// Helper function to get current timestamp in milliseconds
static uint64_t GetCurrentTimestampMs() {
    return (uint64_t)(CFAbsoluteTimeGetCurrent() * 1000.0);
}

// Helper function to check if a display's gamma is currently blacked out (all zeros).
// Returns true if gamma appears to be blacked out, false otherwise.
static bool IsDisplayBlackedOut(CGDirectDisplayID display) {
    uint32_t capacity = CGDisplayGammaTableCapacity(display);
    if (capacity == 0) {
        return true; // Can't check, assume it's fine
    }
    
    std::vector<CGGammaValue> red(capacity), green(capacity), blue(capacity);
    uint32_t sampleCount = 0;
    if (CGGetDisplayTransferByTable(display, capacity, red.data(), green.data(), blue.data(), &sampleCount) != kCGErrorSuccess) {
        return true; // Can't read, assume it's fine
    }
    
    // Check if all values are zero (or very close to zero)
    for (uint32_t i = 0; i < sampleCount; i++) {
        if (red[i] > 0.01f || green[i] > 0.01f || blue[i] > 0.01f) {
            return false; // Not blacked out
        }
    }
    return true;
}

// Internal function that monitors and enforces blackout for a period after display reconfiguration.
// This function checks gamma values periodically and reapplies blackout if needed.
// Must NOT be called while holding g_privacyModeMutex (it acquires the lock internally).
static void RunBlackoutMonitor() {
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(GAMMA_CHECK_INTERVAL_MS * NSEC_PER_MSEC)), dispatch_get_main_queue(), ^{
        std::lock_guard<std::mutex> lock(g_privacyModeMutex);
        
        if (!g_privacyModeActive) {
            g_blackoutReapplicationScheduled = false;
            return;
        }
        
        uint64_t now = GetCurrentTimestampMs();
        
        // Calculate effective end time based on the last reconfig event
        uint64_t effectiveEndTime = g_lastReconfigTimestamp + DISPLAY_RECONFIG_MONITOR_DURATION_MS;
        
        // Check all displays and reapply blackout if any has been restored
        uint32_t onlineCount = 0;
        CGGetOnlineDisplayList(0, NULL, &onlineCount);
        std::vector<CGDirectDisplayID> onlineDisplays(onlineCount);
        CGGetOnlineDisplayList(onlineCount, onlineDisplays.data(), &onlineCount);
        
        bool needsReapply = false;
        for (uint32_t i = 0; i < onlineCount; i++) {
            if (!IsDisplayBlackedOut(onlineDisplays[i])) {
                needsReapply = true;
                break;
            }
        }
        
        if (needsReapply) {
            NSLog(@"Gamma was restored by system, reapplying blackout");
            ApplyBlackoutToAllDisplays();
        }
        
        // Continue monitoring if we haven't reached the end time
        if (now < effectiveEndTime) {
            RunBlackoutMonitor();
        } else {
            NSLog(@"Blackout monitoring period ended");
            g_blackoutReapplicationScheduled = false;
        }
    });
}

// Helper function to start monitoring and enforcing blackout after display reconfiguration.
// This is used after display reconfiguration events because macOS may restore
// default gamma (via ColorSync) at unpredictable times after display changes.
// Note: This function should be called while holding g_privacyModeMutex.
static void ScheduleDelayedBlackoutReapplication(const char* reason) {
    // Update timestamp to current time
    g_lastReconfigTimestamp = GetCurrentTimestampMs();
    
    NSLog(@"Starting blackout monitor: %s", reason);
    
    // Only schedule if not already scheduled
    if (!g_blackoutReapplicationScheduled) {
        g_blackoutReapplicationScheduled = true;
        RunBlackoutMonitor();
    }
    // If already scheduled, the running monitor will see the updated timestamp
    // and extend its monitoring period
}

// Display reconfiguration callback to handle display connect/disconnect events
//
// IMPORTANT: When errors occur in this callback, we use ScheduleAsyncPrivacyModeShutdown()
// instead of calling TurnOffPrivacyModeInternal() directly. This is because:
// 1. TurnOffPrivacyModeInternal() calls CGDisplayRemoveReconfigurationCallback to unregister
//    this callback, and unregistering a callback from within itself is not explicitly
//    guaranteed to be safe by Apple documentation.
// 2. Using async dispatch ensures we're completely outside the callback context when
//    performing the cleanup, avoiding any potential undefined behavior.
static void DisplayReconfigurationCallback(CGDirectDisplayID display, CGDisplayChangeSummaryFlags flags, void *userInfo) {
    (void)userInfo;
    
    // Note: We need to handle the callback carefully because:
    // 1. macOS may call this callback multiple times during display reconfiguration
    // 2. The system may restore ColorSync settings after our gamma change
    // 3. We should not hold the lock for too long in the callback
    
    // Skip begin configuration flag - wait for the actual change
    if (flags & kCGDisplayBeginConfigurationFlag) {
        return;
    }
    
    std::lock_guard<std::mutex> lock(g_privacyModeMutex);
    
    if (!g_privacyModeActive) {
        return;
    }

    if (g_privacyUsingImageOverlay) {
        dispatch_async(dispatch_get_main_queue(), ^{
            std::lock_guard<std::mutex> innerLock(g_privacyModeMutex);
            if (g_privacyModeActive && g_privacyUsingImageOverlay && g_privacyCustomImage) {
                ShowPrivacyImageWindowsOnMainThread(g_privacyCustomImage, g_privacyCustomFitCover);
            }
        });
        return;
    }
    
    if (flags & kCGDisplayAddFlag) {
        // A display was added - apply blackout to it
        NSLog(@"Display %u added during privacy mode, applying blackout", (unsigned)display);
        std::string uuid = GetDisplayUUID(display);
        if (uuid.empty()) {
            NSLog(@"Failed to get UUID for newly added display %u, exiting privacy mode", (unsigned)display);
            ScheduleAsyncPrivacyModeShutdown("Failed to get UUID for newly added display");
            return;
        }
        
        // Save original gamma if not already saved for this UUID
        if (g_originalGammas.find(uuid) == g_originalGammas.end()) {
            uint32_t capacity = CGDisplayGammaTableCapacity(display);
            if (capacity > 0) {
                std::vector<CGGammaValue> red(capacity), green(capacity), blue(capacity);
                uint32_t sampleCount = 0;
                if (CGGetDisplayTransferByTable(display, capacity, red.data(), green.data(), blue.data(), &sampleCount) == kCGErrorSuccess) {
                    std::vector<CGGammaValue> all;
                    all.insert(all.end(), red.begin(), red.begin() + sampleCount);
                    all.insert(all.end(), green.begin(), green.begin() + sampleCount);
                    all.insert(all.end(), blue.begin(), blue.begin() + sampleCount);
                    g_originalGammas[uuid] = all;
                } else {
                    NSLog(@"DisplayReconfigurationCallback: Failed to get gamma table for display %u (UUID: %s), exiting privacy mode", (unsigned)display, uuid.c_str());
                    ScheduleAsyncPrivacyModeShutdown("Failed to get gamma table for newly added display");
                    return;
                }
            } else {
                NSLog(@"DisplayReconfigurationCallback: Display %u (UUID: %s) has zero gamma table capacity, exiting privacy mode", (unsigned)display, uuid.c_str());
                ScheduleAsyncPrivacyModeShutdown("Newly added display has zero gamma table capacity");
                return;
            }
        }
        
        // Apply blackout to the new display immediately
        if (!ApplyBlackoutToDisplay(display)) {
            NSLog(@"DisplayReconfigurationCallback: Failed to blackout display %u (UUID: %s), exiting privacy mode", (unsigned)display, uuid.c_str());
            ScheduleAsyncPrivacyModeShutdown("Failed to blackout newly added display");
            return;
        }
        
        // Schedule a delayed re-application to handle ColorSync restoration
        // macOS may restore default gamma for ALL displays after a new display is added,
        // so we need to reapply blackout to all online displays, not just the new one
        ScheduleDelayedBlackoutReapplication("after new display added");
    } else if (flags & kCGDisplayRemoveFlag) {
        // A display was removed - update our mapping and reapply blackout to remaining displays
        NSLog(@"Display %u removed during privacy mode", (unsigned)display);
        std::string uuid = GetDisplayUUID(display);
        (void)uuid; // UUID retrieved for potential future use or logging
        
        // When a display is removed, macOS may reconfigure other displays and restore their gamma.
        // Schedule a delayed re-application of blackout to all remaining online displays.
        ScheduleDelayedBlackoutReapplication("after display removal");
    } else if (flags & kCGDisplaySetModeFlag) {
        // Display mode changed (resolution change, ColorSync/Night Shift interference, etc.)
        // macOS resets gamma to default when display mode changes, so we need to reapply blackout.
        // Schedule a delayed re-application because ColorSync restoration happens asynchronously.
        NSLog(@"Display %u mode changed during privacy mode, reapplying blackout", (unsigned)display);
        ScheduleDelayedBlackoutReapplication("after display mode change");
    }
}

CGEventRef MyEventTapCallback(CGEventTapProxy proxy, CGEventType type, CGEventRef event, void *refcon) {
    (void)proxy;
    (void)refcon;
    
    // Handle EventTap being disabled by system timeout
    if (type == kCGEventTapDisabledByTimeout) {
        NSLog(@"EventTap was disabled by timeout, re-enabling");
        if (g_eventTap) {
            CGEventTapEnable(g_eventTap, true);
        }
        return event;
    }
    
    // Handle EventTap being disabled by user input
    if (type == kCGEventTapDisabledByUserInput) {
        NSLog(@"EventTap was disabled by user input, re-enabling");
        if (g_eventTap) {
            CGEventTapEnable(g_eventTap, true);
        }
        return event;
    }
    
    // Allow events explicitly injected by enigo (remote input), identified via custom user data.
    int64_t userData = CGEventGetIntegerValueField(event, kCGEventSourceUserData);
    if (userData == ENIGO_INPUT_EXTRA_VALUE) {
        return event;
    }
    // Local Ctrl + P exits privacy mode (and disconnects remote if enabled);
    // Ctrl + Shift + P always exits privacy mode and disconnects remote sessions.
    if (type == kCGEventKeyDown &&
        CGEventGetIntegerValueField(event, kCGEventSourceStateID) == kCGEventSourceStateHIDSystemState) {
        CGEventFlags flags = CGEventGetFlags(event);
        int64_t keycode = CGEventGetIntegerValueField(event, kCGKeyboardEventKeycode);
        if ((flags & kCGEventFlagMaskControl) && keycode == 35 /* kVK_ANSI_P */) {
            if (CGEventGetIntegerValueField(event, kCGKeyboardEventAutorepeat) == 0) {
                bool forceDisconnect = (flags & kCGEventFlagMaskShift) != 0;
                NSLog(@"MacSetPrivacyMode: Local Ctrl+%sP pressed, triggering Rust privacy exit",
                      forceDisconnect ? "Shift+" : "");
                rust_macos_on_local_privacy_exit(forceDisconnect);
            }
            return NULL;
        }
    }
    // Block local physical HID input.
    if (CGEventGetIntegerValueField(event, kCGEventSourceStateID) == kCGEventSourceStateHIDSystemState) {
        return NULL;
    }
    return event;
}

// Helper function to set up EventTap on the main thread
// Returns true if EventTap was successfully created and enabled
static bool SetupEventTapOnMainThread() {
    __block bool success = false;
    
    void (^setupBlock)(void) = ^{
        if (g_eventTap) {
            // Already set up
            success = true;
            return;
        }
        
        // Note: kCGEventTapDisabledByTimeout and kCGEventTapDisabledByUserInput are special
        // notification types (0xFFFFFFFE and 0xFFFFFFFF) that are delivered via the callback's
        // type parameter, not through the event mask. They should NOT be included in eventMask
        // as bit-shifting by these values causes undefined behavior.
        CGEventMask eventMask = (1 << kCGEventKeyDown) | (1 << kCGEventKeyUp) |
                                (1 << kCGEventLeftMouseDown) | (1 << kCGEventLeftMouseUp) |
                                (1 << kCGEventRightMouseDown) | (1 << kCGEventRightMouseUp) |
                                (1 << kCGEventOtherMouseDown) | (1 << kCGEventOtherMouseUp) |
                                (1 << kCGEventLeftMouseDragged) | (1 << kCGEventRightMouseDragged) |
                                (1 << kCGEventOtherMouseDragged) |
                                (1 << kCGEventMouseMoved) | (1 << kCGEventScrollWheel);
        
        g_eventTap = CGEventTapCreate(kCGHIDEventTap, kCGHeadInsertEventTap, kCGEventTapOptionDefault,
                                      eventMask, MyEventTapCallback, NULL);
        if (g_eventTap) {
            g_runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_eventTap, 0);
            CFRunLoopAddSource(CFRunLoopGetMain(), g_runLoopSource, kCFRunLoopCommonModes);
            CGEventTapEnable(g_eventTap, true);
            success = true;
        } else {
            NSLog(@"MacSetPrivacyMode: Failed to create CGEventTap; input blocking not enabled.");
            success = false;
        }
    };
    
    // Execute on main thread to ensure CFRunLoop operations are safe.
    // Use dispatch_sync if not on main thread, otherwise execute directly to avoid deadlock.
    //
    // IMPORTANT: Potential deadlock consideration:
    // Using dispatch_sync while holding g_privacyModeMutex could deadlock if the main thread
    // tries to acquire g_privacyModeMutex. Currently this is safe because:
    // 1. MacSetPrivacyMode (which holds the mutex) is only called from background threads
    // 2. The main thread never directly calls MacSetPrivacyMode
    // If this assumption changes in the future, consider releasing the mutex before dispatch_sync
    // or restructuring the locking strategy.
    if ([NSThread isMainThread]) {
        setupBlock();
    } else {
        dispatch_sync(dispatch_get_main_queue(), setupBlock);
    }
    
    return success;
}

// Helper function to tear down EventTap on the main thread
static void TeardownEventTapOnMainThread() {
    void (^teardownBlock)(void) = ^{
        if (g_eventTap) {
            CGEventTapEnable(g_eventTap, false);
            CFRunLoopRemoveSource(CFRunLoopGetMain(), g_runLoopSource, kCFRunLoopCommonModes);
            CFRelease(g_runLoopSource);
            CFRelease(g_eventTap);
            g_eventTap = NULL;
            g_runLoopSource = NULL;
        }
    };
    
    // Execute on main thread to ensure CFRunLoop operations are safe.
    //
    // NOTE: We use dispatch_sync here instead of dispatch_async because:
    // 1. TurnOffPrivacyModeInternal() expects EventTap to be fully torn down before
    //    proceeding with gamma restoration - using async would cause race conditions.
    // 2. The caller (MacSetPrivacyMode) needs deterministic cleanup order.
    //
    // IMPORTANT: Potential deadlock consideration (same as SetupEventTapOnMainThread):
    // Using dispatch_sync while holding g_privacyModeMutex could deadlock if the main thread
    // tries to acquire g_privacyModeMutex. Currently this is safe because:
    // 1. MacSetPrivacyMode (which holds the mutex) is only called from background threads
    // 2. The main thread never directly calls MacSetPrivacyMode
    // If this assumption changes in the future, consider releasing the mutex before dispatch_sync
    // or restructuring the locking strategy.
    if ([NSThread isMainThread]) {
        teardownBlock();
    } else {
        dispatch_sync(dispatch_get_main_queue(), teardownBlock);
    }
}

// Internal function to turn off privacy mode without acquiring the mutex
// Must be called while holding g_privacyModeMutex
static bool TurnOffPrivacyModeInternal() {
    if (!g_privacyModeActive) {
        return true;
    }
    
    // 1. Unregister display reconfiguration callback
    CGDisplayRemoveReconfigurationCallback(DisplayReconfigurationCallback, NULL);
    
    // 2. Input - restore (tear down EventTap on main thread)
    TeardownEventTapOnMainThread();
    MacPrivacyRestoreOutput();

    bool restoreSuccess = true;
    if (g_privacyUsingImageOverlay) {
        ClosePrivacyImageWindowsOnMainThread();
        if (g_privacyCustomImage) {
            [g_privacyCustomImage release];
            g_privacyCustomImage = nil;
        }
        g_privacyUsingImageOverlay = false;
    } else {
        // 3. Gamma - restore using UUID to find current DisplayID
        restoreSuccess = RestoreAllGammas();

        // 4. Fallback: Always call CGDisplayRestoreColorSyncSettings as a safety net
        // This ensures displays return to normal even if our restoration failed or
        // if the system (ColorSync/Night Shift) modified gamma during privacy mode
        CGDisplayRestoreColorSyncSettings();
    }
    
    // Clean up
    g_originalGammas.clear();
    g_privacyModeActive = false;
    g_privacyModeShutdownRequested = false;
    g_lastReconfigTimestamp = 0;
    g_blackoutReapplicationScheduled = false;
    
    return restoreSuccess;
}

extern "C" bool MacSetPrivacyModeWithImage(bool on, const char *image_path, const char *fit_mode) {
    if (!on && ![NSThread isMainThread]) {
        {
            std::lock_guard<std::mutex> lock(g_privacyModeMutex);
            if (!g_privacyModeActive) {
                return true;
            }
        }
        // The blackout monitor, the reconfiguration callback and the deferred shutdown lock
        // g_privacyModeMutex on the main thread, so the teardown must not wait for the main
        // queue while holding the mutex. Turn privacy mode off on the main queue instead.
        __block bool result = true;
        dispatch_sync(dispatch_get_main_queue(), ^{
            result = MacSetPrivacyModeWithImage(false, NULL, NULL);
        });
        return result;
    }
    std::lock_guard<std::mutex> lock(g_privacyModeMutex);
    if (on) {
        // Already in privacy mode
        if (g_privacyModeActive) {
            return true;
        }

        // 1. Input Blocking - set up EventTap on main thread
        if (!SetupEventTapOnMainThread()) {
            return false;
        }

        // 2. Custom image overlay path (if configured and readable)
        if (image_path != NULL && image_path[0] != '\0') {
            NSString *nsPath = [NSString stringWithUTF8String:image_path];
            NSImage *loaded = nsPath ? [[NSImage alloc] initWithContentsOfFile:nsPath] : nil;
            if (loaded && loaded.size.width > 0 && loaded.size.height > 0) {
                bool fitCover = !(fit_mode != NULL && strcmp(fit_mode, "contain") == 0);
                if (ShowPrivacyImageWindowsOnMainThread(loaded, fitCover)) {
                    if (g_privacyCustomImage) {
                        [g_privacyCustomImage release];
                    }
                    g_privacyCustomImage = loaded;
                    g_privacyCustomFitCover = fitCover;
                    g_privacyUsingImageOverlay = true;
                    CGDisplayRegisterReconfigurationCallback(DisplayReconfigurationCallback, NULL);
                    g_privacyModeActive = true;
                    return true;
                }
                [loaded release];
                NSLog(@"MacSetPrivacyModeWithImage: Failed to show image overlay, falling back to gamma blackout");
            } else {
                [loaded release];
                NSLog(@"MacSetPrivacyModeWithImage: Failed to load custom image %s, falling back to gamma blackout", image_path);
            }
        }

        // 3. Register display reconfiguration callback to handle hot-plug events
        CGDisplayRegisterReconfigurationCallback(DisplayReconfigurationCallback, NULL);

        // 4. Gamma Blackout
        uint32_t count = 0;
        CGGetOnlineDisplayList(0, NULL, &count);
        std::vector<CGDirectDisplayID> displays(count);
        CGGetOnlineDisplayList(count, displays.data(), &count);

        uint32_t blackoutSuccessCount = 0;
        uint32_t blackoutAttemptCount = 0;

        for (uint32_t i = 0; i < count; i++) {
            CGDirectDisplayID d = displays[i];
            std::string uuid = GetDisplayUUID(d);
            
            if (uuid.empty()) {
                NSLog(@"MacSetPrivacyMode: Failed to get UUID for display %u, privacy mode requires all displays", (unsigned)d);
                // Privacy mode requires ALL connected displays to be successfully blacked out 
                // to ensure user privacy. If we can't identify a display (no UUID), 
                // we can't safely manage its state or restore it later.
                // Therefore, we must abort the entire operation and clean up any resources
                // already allocated (like event taps and reconfiguration callbacks).
                CGDisplayRemoveReconfigurationCallback(DisplayReconfigurationCallback, NULL);
                TeardownEventTapOnMainThread();
                // Restore gamma for displays that were already blacked out before this failure
                if (!RestoreAllGammas()) {
                    // If any display failed to restore, use system reset as fallback
                    CGDisplayRestoreColorSyncSettings();
                }
                g_originalGammas.clear();
                return false;
            }
            
            // Save original gamma using UUID as key (stable across reconnections)
            if (g_originalGammas.find(uuid) == g_originalGammas.end()) {
                uint32_t capacity = CGDisplayGammaTableCapacity(d);
                if (capacity > 0) {
                    std::vector<CGGammaValue> red(capacity), green(capacity), blue(capacity);
                    uint32_t sampleCount = 0;
                    if (CGGetDisplayTransferByTable(d, capacity, red.data(), green.data(), blue.data(), &sampleCount) == kCGErrorSuccess) {
                        std::vector<CGGammaValue> all;
                        all.insert(all.end(), red.begin(), red.begin() + sampleCount);
                        all.insert(all.end(), green.begin(), green.begin() + sampleCount);
                        all.insert(all.end(), blue.begin(), blue.begin() + sampleCount);
                        g_originalGammas[uuid] = all;
                    } else {
                        NSLog(@"MacSetPrivacyMode: Failed to get gamma table for display %u (UUID: %s)", (unsigned)d, uuid.c_str());
                    }
                } else {
                    NSLog(@"MacSetPrivacyMode: Display %u (UUID: %s) has zero gamma table capacity, not supported", (unsigned)d, uuid.c_str());
                }
            }

            // Set to black only if we have saved original gamma for this display
            if (g_originalGammas.find(uuid) != g_originalGammas.end()) {
                uint32_t capacity = CGDisplayGammaTableCapacity(d);
                if (capacity > 0) {
                    std::vector<CGGammaValue> zeros(capacity, 0.0f);
                    blackoutAttemptCount++;
                    CGError error = CGSetDisplayTransferByTable(d, capacity, zeros.data(), zeros.data(), zeros.data());
                    if (error != kCGErrorSuccess) {
                        NSLog(@"MacSetPrivacyMode: Failed to blackout display (ID: %u, UUID: %s, error: %d)", (unsigned)d, uuid.c_str(), error);
                    } else {
                        blackoutSuccessCount++;
                    }
                } else {
                    NSLog(@"MacSetPrivacyMode: Display %u (UUID: %s) has zero gamma table capacity for blackout", (unsigned)d, uuid.c_str());
                }
            }
        }
        
        // Return false if any display failed to blackout - privacy mode requires ALL displays to be blacked out
        if (blackoutAttemptCount > 0 && blackoutSuccessCount < blackoutAttemptCount) {
            NSLog(@"MacSetPrivacyMode: Failed to blackout all displays (%u/%u succeeded)", blackoutSuccessCount, blackoutAttemptCount);
            // Clean up: unregister callback and disable event tap since we're failing
            CGDisplayRemoveReconfigurationCallback(DisplayReconfigurationCallback, NULL);
            TeardownEventTapOnMainThread();
            // Restore gamma for displays that were successfully blacked out
            if (!RestoreAllGammas()) {
                // If any display failed to restore, use system reset as fallback
                NSLog(@"Some displays failed to restore gamma during cleanup, using CGDisplayRestoreColorSyncSettings as fallback");
                CGDisplayRestoreColorSyncSettings();
            }
            g_originalGammas.clear();
            return false;
        }
        
        g_privacyModeActive = true;
        return true;

    } else {
        return TurnOffPrivacyModeInternal();
    }
}

extern "C" bool MacSetPrivacyMode(bool on) {
    return MacSetPrivacyModeWithImage(on, NULL, NULL);
}

// Clear stuck synthetic Fn (kVK_Function = 63) / SecondaryFn / NumericPad flags left in
// macOS CombinedSessionState (observed on macOS 27 after navigation/function/keypad keys or
// abrupt disconnects). Preserves standard modifiers (Shift/Ctrl/Option/Command/CapsLock).
extern "C" void MacClearStuckFnAndNumericPadFlags(bool forceReleaseFnKey) {
    const CGKeyCode kFnKeyCode = 63; // kVK_Function
    CGEventFlags combinedFlags = CGEventSourceFlagsState(kCGEventSourceStateCombinedSessionState);
    CGEventFlags hidFlags = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState);
    BOOL fnKeyDown = CGEventSourceKeyState(kCGEventSourceStateCombinedSessionState, kFnKeyCode);
    BOOL hasStickyFn = ((combinedFlags | hidFlags) & kCGEventFlagMaskSecondaryFn) != 0;
    BOOL hasStickyNumPad = ((combinedFlags | hidFlags) & kCGEventFlagMaskNumericPad) != 0;
    if (!fnKeyDown && !hasStickyFn && !hasStickyNumPad) {
        return;
    }
    // Never fight a local physical Fn key press unless explicitly resetting on disconnect.
    if (!forceReleaseFnKey &&
        CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, kFnKeyCode)) {
        return;
    }
    CGEventSourceRef src = CGEventSourceCreate(kCGEventSourceStateCombinedSessionState);
    if (!src) {
        return;
    }
    CGEventFlags cleanFlags =
        combinedFlags & ~(kCGEventFlagMaskSecondaryFn | kCGEventFlagMaskNumericPad);
    if (fnKeyDown) {
        CGEventRef up = CGEventCreateKeyboardEvent(src, kFnKeyCode, false);
        if (up) {
            CGEventSetFlags(up, cleanFlags);
            CGEventSetIntegerValueField(up, kCGEventSourceUserData, ENIGO_INPUT_EXTRA_VALUE);
            CGEventPost(kCGHIDEventTap, up);
            CFRelease(up);
        }
    }
    CGEventRef fc = CGEventCreate(src);
    if (fc) {
        CGEventSetType(fc, kCGEventFlagsChanged);
        // Avoid passing kFnKeyCode when only NumericPad was stuck so macOS Globe key isn't nudged.
        CGEventSetIntegerValueField(fc, kCGKeyboardEventKeycode, fnKeyDown ? (int64_t)kFnKeyCode : 0);
        CGEventSetFlags(fc, cleanFlags);
        CGEventSetIntegerValueField(fc, kCGEventSourceUserData, ENIGO_INPUT_EXTRA_VALUE);
        CGEventPost(kCGHIDEventTap, fc);
        CFRelease(fc);
    }
    CFRelease(src);
}

extern "C" void rust_controlled_indicator_disconnect_all(void);

// Controlled-side indicator overlay (red screen border + click-through top status pill whose
// Disconnect button responds ONLY to local physical HID clicks via a lightweight CGEventTap).
static NSMutableArray<NSWindow *> *g_controlledIndicatorWindows = nil;
static NSMutableArray<NSWindow *> *g_controlledIndicatorPillWindows = nil;
static NSWindow *g_pressedControlledPillWin = nil;
static NSString *g_controlledIndicatorLabel = nil;
static id g_controlledIndicatorObserver = nil;
static CFMachPortRef g_controlledIndicatorEventTap = NULL;
static CFRunLoopSourceRef g_controlledIndicatorRunLoopSource = NULL;

@interface RustDeskControlledBorderView : NSView
@end

@implementation RustDeskControlledBorderView
- (BOOL)isOpaque {
    return NO;
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor clearColor] setFill];
    NSRectFill(self.bounds);

    CGFloat border = 6.0;
    NSRect bounds = self.bounds;
    [[NSColor colorWithRed:0.90 green:0.22 blue:0.21 alpha:0.92] setFill];
    NSRectFill(NSMakeRect(0, bounds.size.height - border, bounds.size.width, border));
    NSRectFill(NSMakeRect(0, 0, bounds.size.width, border));
    NSRectFill(NSMakeRect(0, border, border, fmax(0.0, bounds.size.height - 2 * border)));
    NSRectFill(NSMakeRect(bounds.size.width - border, border, border, fmax(0.0, bounds.size.height - 2 * border)));
}
@end

@interface RustDeskControlledPillPanel : NSPanel
@end

@implementation RustDeskControlledPillPanel
- (BOOL)canBecomeKeyWindow {
    return NO;
}

- (BOOL)canBecomeMainWindow {
    return NO;
}
@end

@interface RustDeskControlledPillView : NSView
@property (nonatomic, copy) NSString *labelText;
@property (nonatomic, assign) BOOL buttonHovered;
@property (nonatomic, assign) BOOL buttonPressed;
- (NSRect)disconnectButtonRect;
@end

@implementation RustDeskControlledPillView
- (void)dealloc {
    [_labelText release];
    [super dealloc];
}

- (BOOL)isOpaque {
    return NO;
}

- (NSRect)disconnectButtonRect {
    NSRect bounds = self.bounds;
    CGFloat btnW = 54.0;
    CGFloat btnH = 22.0;
    CGFloat btnX = fmax(0.0, bounds.size.width - btnW - 6.0);
    CGFloat btnY = (bounds.size.height - btnH) * 0.5;
    return NSMakeRect(btnX, btnY, btnW, btnH);
}

- (void)drawRect:(NSRect)dirtyRect {
    (void)dirtyRect;
    [[NSColor clearColor] setFill];
    NSRectFill(self.bounds);

    NSRect bounds = self.bounds;
    CGFloat radius = bounds.size.height * 0.5;
    NSBezierPath *pillPath = [NSBezierPath bezierPathWithRoundedRect:bounds xRadius:radius yRadius:radius];
    [[NSColor colorWithRed:0.83 green:0.18 blue:0.18 alpha:0.95] setFill];
    [pillPath fill];

    // Leading white dot
    NSBezierPath *dot = [NSBezierPath bezierPathWithOvalInRect:NSMakeRect(13.0, (bounds.size.height - 8.0) * 0.5, 8.0, 8.0)];
    [[NSColor whiteColor] setFill];
    [dot fill];

    NSRect btnRect = [self disconnectButtonRect];

    NSString *text = self.labelText.length > 0 ? self.labelText : @"正在被远程控制";
    NSMutableParagraphStyle *para = [[[NSMutableParagraphStyle alloc] init] autorelease];
    para.lineBreakMode = NSLineBreakByTruncatingTail;
    NSDictionary *attrs = @{
        NSFontAttributeName: [NSFont boldSystemFontOfSize:13.0],
        NSForegroundColorAttributeName: [NSColor whiteColor],
        NSParagraphStyleAttributeName: para
    };
    NSSize textSize = [text sizeWithAttributes:attrs];
    CGFloat textX = 27.0;
    CGFloat textW = fmax(0.0, btnRect.origin.x - textX - 10.0);
    NSRect textRect = NSMakeRect(textX, (bounds.size.height - textSize.height) * 0.5, textW, textSize.height);
    [text drawInRect:textRect withAttributes:attrs];

    // Disconnect pill button
    NSBezierPath *btnPath = [NSBezierPath bezierPathWithRoundedRect:btnRect
                                                            xRadius:(btnRect.size.height * 0.5)
                                                            yRadius:(btnRect.size.height * 0.5)];
    if (_buttonPressed) {
        [[NSColor colorWithRed:1.0 green:0.84 blue:0.84 alpha:0.98] setFill];
    } else if (_buttonHovered) {
        [[NSColor whiteColor] setFill];
    } else {
        [[NSColor colorWithWhite:1.0 alpha:0.92] setFill];
    }
    [btnPath fill];

    NSString *btnText = @"断开";
    NSDictionary *btnAttrs = @{
        NSFontAttributeName: [NSFont boldSystemFontOfSize:12.0],
        NSForegroundColorAttributeName: _buttonHovered
            ? [NSColor colorWithRed:0.72 green:0.11 blue:0.11 alpha:1.0]
            : [NSColor colorWithRed:0.78 green:0.16 blue:0.16 alpha:1.0]
    };
    NSSize btnTextSize = [btnText sizeWithAttributes:btnAttrs];
    NSRect btnTextRect = NSMakeRect(
        btnRect.origin.x + (btnRect.size.width - btnTextSize.width) * 0.5,
        btnRect.origin.y + (btnRect.size.height - btnTextSize.height) * 0.5,
        btnTextSize.width,
        btnTextSize.height
    );
    [btnText drawInRect:btnTextRect withAttributes:btnAttrs];
}
@end

static NSPoint QuartzPointToAppKitPoint(CGPoint quartzPt) {
    CGFloat primaryHeight = CGDisplayBounds(CGMainDisplayID()).size.height;
    return NSMakePoint(quartzPt.x, primaryHeight - quartzPt.y);
}

static BOOL AppKitPointHitsPillDisconnectButton(NSWindow *pillWin, NSPoint appKitPt) {
    if (!pillWin) {
        return NO;
    }
    NSRect frame = pillWin.frame;
    if (!NSPointInRect(appKitPt, frame)) {
        return NO;
    }
    NSView *contentView = pillWin.contentView;
    if (![contentView isKindOfClass:[RustDeskControlledPillView class]]) {
        return NO;
    }
    RustDeskControlledPillView *pillView = (RustDeskControlledPillView *)contentView;
    NSPoint localPt = NSMakePoint(appKitPt.x - frame.origin.x, appKitPt.y - frame.origin.y);
    return NSPointInRect(localPt, [pillView disconnectButtonRect]);
}

static CGEventRef ControlledIndicatorEventTapCallback(
    CGEventTapProxy proxy,
    CGEventType type,
    CGEventRef event,
    void *refcon
) {
    (void)proxy;
    (void)refcon;

    if (type == kCGEventTapDisabledByTimeout || type == kCGEventTapDisabledByUserInput) {
        if (g_controlledIndicatorEventTap) {
            CGEventTapEnable(g_controlledIndicatorEventTap, true);
        }
        return event;
    }

    if (!g_controlledIndicatorPillWindows || g_controlledIndicatorPillWindows.count == 0) {
        g_pressedControlledPillWin = nil;
        return event;
    }

    // Only react to local physical HID mouse events. Remote mouse events injected by enigo use
    // kCGEventSourceStateCombinedSessionState (and non-mouse events may also carry
    // ENIGO_INPUT_EXTRA_VALUE). Because pillWin has ignoresMouseEvents=YES, returning `event`
    // guarantees remote clicks pass straight through with zero dead zone or accidental disconnect.
    int64_t userData = CGEventGetIntegerValueField(event, kCGEventSourceUserData);
    if (userData == ENIGO_INPUT_EXTRA_VALUE) {
        return event;
    }
    if (CGEventGetIntegerValueField(event, kCGEventSourceStateID) != kCGEventSourceStateHIDSystemState) {
        return event;
    }

    NSPoint appKitPt = QuartzPointToAppKitPoint(CGEventGetLocation(event));

    if (type == kCGEventMouseMoved) {
        for (NSWindow *pillWin in g_controlledIndicatorPillWindows) {
            if (![pillWin.contentView isKindOfClass:[RustDeskControlledPillView class]]) {
                continue;
            }
            RustDeskControlledPillView *pillView = (RustDeskControlledPillView *)pillWin.contentView;
            BOOL hovered = AppKitPointHitsPillDisconnectButton(pillWin, appKitPt);
            if (pillView.buttonHovered != hovered) {
                pillView.buttonHovered = hovered;
                [pillView setNeedsDisplay:YES];
            }
        }
        return event;
    }

    if (type == kCGEventLeftMouseDown) {
        for (NSWindow *pillWin in g_controlledIndicatorPillWindows) {
            if (AppKitPointHitsPillDisconnectButton(pillWin, appKitPt)) {
                RustDeskControlledPillView *pillView = (RustDeskControlledPillView *)pillWin.contentView;
                pillView.buttonHovered = YES;
                pillView.buttonPressed = YES;
                [pillView setNeedsDisplay:YES];
                g_pressedControlledPillWin = pillWin;
                return NULL;
            }
        }
        return event;
    }

    if (type == kCGEventLeftMouseDragged) {
        if (g_pressedControlledPillWin) {
            BOOL hovered = AppKitPointHitsPillDisconnectButton(g_pressedControlledPillWin, appKitPt);
            if ([g_pressedControlledPillWin.contentView isKindOfClass:[RustDeskControlledPillView class]]) {
                RustDeskControlledPillView *pillView =
                    (RustDeskControlledPillView *)g_pressedControlledPillWin.contentView;
                if (pillView.buttonHovered != hovered) {
                    pillView.buttonHovered = hovered;
                    [pillView setNeedsDisplay:YES];
                }
            }
            return NULL;
        }
        return event;
    }

    if (type == kCGEventLeftMouseUp) {
        if (g_pressedControlledPillWin) {
            NSWindow *pressedWin = g_pressedControlledPillWin;
            g_pressedControlledPillWin = nil;
            BOOL trigger = AppKitPointHitsPillDisconnectButton(pressedWin, appKitPt);
            if ([pressedWin.contentView isKindOfClass:[RustDeskControlledPillView class]]) {
                RustDeskControlledPillView *pillView =
                    (RustDeskControlledPillView *)pressedWin.contentView;
                pillView.buttonPressed = NO;
                pillView.buttonHovered = trigger;
                [pillView setNeedsDisplay:YES];
            }
            if (trigger) {
                NSLog(@"MacSetControlledIndicator: Local Disconnect button clicked");
                dispatch_async(dispatch_get_main_queue(), ^{
                    rust_controlled_indicator_disconnect_all();
                });
            }
            return NULL;
        }
        return event;
    }

    return event;
}

static void SetupControlledIndicatorEventTapOnMainThread(void) {
    if (g_controlledIndicatorEventTap) {
        CGEventTapEnable(g_controlledIndicatorEventTap, true);
        return;
    }
    CGEventMask mask =
        CGEventMaskBit(kCGEventMouseMoved) |
        CGEventMaskBit(kCGEventLeftMouseDown) |
        CGEventMaskBit(kCGEventLeftMouseDragged) |
        CGEventMaskBit(kCGEventLeftMouseUp);
    g_controlledIndicatorEventTap = CGEventTapCreate(
        kCGHIDEventTap,
        kCGHeadInsertEventTap,
        kCGEventTapOptionDefault,
        mask,
        ControlledIndicatorEventTapCallback,
        NULL
    );
    if (!g_controlledIndicatorEventTap) {
        g_controlledIndicatorEventTap = CGEventTapCreate(
            kCGSessionEventTap,
            kCGHeadInsertEventTap,
            kCGEventTapOptionDefault,
            mask,
            ControlledIndicatorEventTapCallback,
            NULL
        );
    }
    if (g_controlledIndicatorEventTap) {
        g_controlledIndicatorRunLoopSource =
            CFMachPortCreateRunLoopSource(kCFAllocatorDefault, g_controlledIndicatorEventTap, 0);
        CFRunLoopAddSource(CFRunLoopGetMain(), g_controlledIndicatorRunLoopSource, kCFRunLoopCommonModes);
        CGEventTapEnable(g_controlledIndicatorEventTap, true);
    } else {
        NSLog(@"MacSetControlledIndicator: Failed to create local-only CGEventTap; banner stays click-through");
    }
}

static void TeardownControlledIndicatorEventTapOnMainThread(void) {
    g_pressedControlledPillWin = nil;
    if (g_controlledIndicatorEventTap) {
        CGEventTapEnable(g_controlledIndicatorEventTap, false);
        if (g_controlledIndicatorRunLoopSource) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), g_controlledIndicatorRunLoopSource, kCFRunLoopCommonModes);
            CFRelease(g_controlledIndicatorRunLoopSource);
            g_controlledIndicatorRunLoopSource = NULL;
        }
        CFMachPortInvalidate(g_controlledIndicatorEventTap);
        CFRelease(g_controlledIndicatorEventTap);
        g_controlledIndicatorEventTap = NULL;
    }
}

static void RebuildControlledIndicatorOnMainThread() {
    g_pressedControlledPillWin = nil;
    if (g_controlledIndicatorPillWindows) {
        [g_controlledIndicatorPillWindows removeAllObjects];
    }
    if (g_controlledIndicatorWindows) {
        for (NSWindow *win in g_controlledIndicatorWindows) {
            [win orderOut:nil];
            [win close];
        }
        [g_controlledIndicatorWindows removeAllObjects];
    }
    if (!g_controlledIndicatorLabel || g_controlledIndicatorLabel.length == 0) {
        TeardownControlledIndicatorEventTapOnMainThread();
        PostLocalOverlayChangedNotification();
        return;
    }
    if (!g_controlledIndicatorWindows) {
        g_controlledIndicatorWindows = [[NSMutableArray alloc] init];
    }
    if (!g_controlledIndicatorPillWindows) {
        g_controlledIndicatorPillWindows = [[NSMutableArray alloc] init];
    }
    NSDictionary *labelAttrs = @{
        NSFontAttributeName: [NSFont boldSystemFontOfSize:13.0]
    };
    NSSize textSize = [g_controlledIndicatorLabel sizeWithAttributes:labelAttrs];
    for (NSScreen *screen in [NSScreen screens]) {
        NSRect frame = screen.frame;
        NSRect visible = screen.visibleFrame;
        CGFloat topInset = fmax(0.0, NSMaxY(frame) - NSMaxY(visible));

        // 1. Fullscreen click-through red border window
        NSWindow *borderWin = [[NSWindow alloc] initWithContentRect:frame
                                                          styleMask:NSWindowStyleMaskBorderless
                                                            backing:NSBackingStoreBuffered
                                                              defer:NO];
        [borderWin setReleasedWhenClosed:NO];
        [borderWin setTitle:kRustDeskLocalOnlyOverlayTitle];
        [borderWin setLevel:(NSStatusWindowLevel + 1)];
        [borderWin setOpaque:NO];
        [borderWin setBackgroundColor:[NSColor clearColor]];
        [borderWin setHasShadow:NO];
        [borderWin setIgnoresMouseEvents:YES];
        [borderWin setSharingType:NSWindowSharingNone];
        [borderWin setCollectionBehavior:(NSWindowCollectionBehaviorCanJoinAllSpaces |
                                          NSWindowCollectionBehaviorFullScreenAuxiliary |
                                          NSWindowCollectionBehaviorStationary)];
        RustDeskControlledBorderView *borderView =
            [[RustDeskControlledBorderView alloc] initWithFrame:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
        [borderWin setContentView:borderView];
        [borderView release];
        [borderWin setFrame:frame display:YES];
        [borderWin orderFrontRegardless];
        [g_controlledIndicatorWindows addObject:borderWin];
        [borderWin release];

        // 2. Click-through top status pill panel (local physical clicks on Disconnect are handled
        //    by ControlledIndicatorEventTapCallback so remote clicks pass through cleanly).
        CGFloat pillH = 32.0;
        CGFloat pillW = fmin(frame.size.width - 40.0, fmax(240.0, textSize.width + 108.0));
        CGFloat pillX = frame.origin.x + (frame.size.width - pillW) * 0.5;
        CGFloat pillY = frame.origin.y + frame.size.height - fmax(topInset, 6.0) - pillH - 6.0;
        NSRect pillFrame = NSMakeRect(pillX, pillY, pillW, pillH);

        RustDeskControlledPillPanel *pillWin =
            [[RustDeskControlledPillPanel alloc] initWithContentRect:pillFrame
                                                           styleMask:(NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel)
                                                             backing:NSBackingStoreBuffered
                                                               defer:NO];
        [pillWin setReleasedWhenClosed:NO];
        [pillWin setTitle:kRustDeskLocalOnlyOverlayTitle];
        [pillWin setOpaque:NO];
        [pillWin setBackgroundColor:[NSColor clearColor]];
        [pillWin setHasShadow:YES];
        [pillWin setIgnoresMouseEvents:YES];
        [pillWin setFloatingPanel:YES];
        [pillWin setLevel:(NSStatusWindowLevel + 2)];
        [pillWin setHidesOnDeactivate:NO];
        [pillWin setSharingType:NSWindowSharingNone];
        [pillWin setCollectionBehavior:(NSWindowCollectionBehaviorCanJoinAllSpaces |
                                        NSWindowCollectionBehaviorFullScreenAuxiliary |
                                        NSWindowCollectionBehaviorStationary)];
        RustDeskControlledPillView *pillView =
            [[RustDeskControlledPillView alloc] initWithFrame:NSMakeRect(0, 0, pillW, pillH)];
        pillView.labelText = g_controlledIndicatorLabel;
        [pillWin setContentView:pillView];
        [pillView release];
        [pillWin setFrame:pillFrame display:YES];
        [pillWin orderFrontRegardless];
        [g_controlledIndicatorWindows addObject:pillWin];
        [g_controlledIndicatorPillWindows addObject:pillWin];
        [pillWin release];
    }
    if (g_controlledIndicatorPillWindows.count > 0) {
        SetupControlledIndicatorEventTapOnMainThread();
    } else {
        TeardownControlledIndicatorEventTapOnMainThread();
    }
    PostLocalOverlayChangedNotification();
}

extern "C" void MacSetControlledIndicator(bool active, const char *label) {
    NSString *copiedLabel = (active && label != NULL) ? [[NSString alloc] initWithUTF8String:label] : nil;
    dispatch_async(dispatch_get_main_queue(), ^{
        if (g_controlledIndicatorLabel) {
            [g_controlledIndicatorLabel release];
            g_controlledIndicatorLabel = nil;
        }
        if (active && copiedLabel && copiedLabel.length > 0) {
            g_controlledIndicatorLabel = [copiedLabel retain];
            if (!g_controlledIndicatorObserver) {
                g_controlledIndicatorObserver = [[[NSNotificationCenter defaultCenter]
                    addObserverForName:NSApplicationDidChangeScreenParametersNotification
                                object:nil
                                 queue:[NSOperationQueue mainQueue]
                            usingBlock:^(NSNotification *note) {
                                (void)note;
                                RebuildControlledIndicatorOnMainThread();
                            }] retain];
            }
        } else if (g_controlledIndicatorObserver) {
            [[NSNotificationCenter defaultCenter] removeObserver:g_controlledIndicatorObserver];
            [g_controlledIndicatorObserver release];
            g_controlledIndicatorObserver = nil;
        }
        RebuildControlledIndicatorOnMainThread();
        [copiedLabel release];
    });
}

// ScreenCaptureKit video capturer excluding local-only overlay windows (red border & privacy cover).
typedef void (*MacSCFrameCallback)(void *ctx, IOSurfaceRef surface);

#if defined(RUSTDESK_HAS_SCREENCAPTUREKIT)

struct MacSCCapturerState {
    uint32_t display_id = 0;
    size_t width = 0;
    size_t height = 0;
    MacSCFrameCallback callback = NULL;
    void *ctx = NULL;
    std::mutex callback_mutex;
    std::mutex stream_mutex;
    std::atomic<bool> stopped{false};
    std::atomic<bool> refresh_in_flight{false};
    std::atomic<bool> refresh_pending{false};
    dispatch_queue_t sample_queue = NULL;
    dispatch_queue_t control_queue = NULL;
    id stream = nil; // SCStream*
    id delegate = nil; // RustDeskSCStreamOutput*

    ~MacSCCapturerState() {
        if (stream) {
            [stream release];
            stream = nil;
        }
        if (delegate) {
            [delegate release];
            delegate = nil;
        }
        if (sample_queue) {
            dispatch_release(sample_queue);
            sample_queue = NULL;
        }
        if (control_queue) {
            dispatch_release(control_queue);
            control_queue = NULL;
        }
    }
};

static std::mutex g_activeSCCapturersMutex;
static std::map<MacSCCapturerState *, std::weak_ptr<MacSCCapturerState>> g_activeSCCapturers;

API_AVAILABLE(macos(13.0))
static SCContentFilter *BuildRustDeskSCContentFilter(SCShareableContent *content, uint32_t display_id) {
    if (!content) {
        return nil;
    }
    SCDisplay *targetDisplay = nil;
    for (SCDisplay *d in content.displays) {
        if (d.displayID == display_id) {
            targetDisplay = d;
            break;
        }
    }
    if (!targetDisplay) {
        return nil;
    }

    NSString *myBundleId = [[NSBundle mainBundle] bundleIdentifier];
    NSMutableArray<SCWindow *> *excluded = [NSMutableArray array];
    for (SCWindow *w in content.windows) {
        BOOL isLocalOnlyTitle =
            (w.title != nil && [w.title isEqualToString:kRustDeskLocalOnlyOverlayTitle]);
        BOOL isRustDeskHighLevelFullOverlay = NO;
        if (!isLocalOnlyTitle && w.owningApplication != nil) {
            NSString *bid = w.owningApplication.bundleIdentifier;
            NSString *appName = w.owningApplication.applicationName;
            BOOL isOurApp =
                (bid != nil && myBundleId != nil && [bid isEqualToString:myBundleId]) ||
                (appName != nil && [appName isEqualToString:@"RustDesk"]);
            if (isOurApp && w.windowLayer >= NSStatusWindowLevel &&
                w.frame.size.width >= 200.0 && w.frame.size.height >= 200.0) {
                isRustDeskHighLevelFullOverlay = YES;
            }
        }
        if (isLocalOnlyTitle || isRustDeskHighLevelFullOverlay) {
            [excluded addObject:w];
        }
    }
    return [[[SCContentFilter alloc] initWithDisplay:targetDisplay excludingWindows:excluded] autorelease];
}

API_AVAILABLE(macos(13.0))
@interface RustDeskSCStreamOutput : NSObject <SCStreamOutput, SCStreamDelegate> {
@public
    std::weak_ptr<MacSCCapturerState> _state;
}
@end

API_AVAILABLE(macos(13.0))
@implementation RustDeskSCStreamOutput
- (void)stream:(SCStream *)stream
didOutputSampleBuffer:(CMSampleBufferRef)sampleBuffer
        ofType:(SCStreamOutputType)type {
    (void)stream;
    if (type != SCStreamOutputTypeScreen || !sampleBuffer || !CMSampleBufferIsValid(sampleBuffer)) {
        return;
    }
    std::shared_ptr<MacSCCapturerState> state = _state.lock();
    if (!state || state->stopped.load(std::memory_order_acquire)) {
        return;
    }

    CFArrayRef attachmentsArray = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, false);
    if (attachmentsArray && CFArrayGetCount(attachmentsArray) > 0) {
        CFDictionaryRef attachments = (CFDictionaryRef)CFArrayGetValueAtIndex(attachmentsArray, 0);
        if (attachments) {
            CFNumberRef statusNum =
                (CFNumberRef)CFDictionaryGetValue(attachments, (CFStringRef)SCStreamFrameInfoStatus);
            if (statusNum) {
                NSInteger status = 0;
                if (CFNumberGetValue(statusNum, kCFNumberNSIntegerType, &status) &&
                    status != SCFrameStatusComplete) {
                    return;
                }
            }
        }
    }

    CVImageBufferRef pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer);
    if (!pixelBuffer) {
        return;
    }
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(pixelBuffer);
    if (!surface) {
        return;
    }
    if (IOSurfaceGetHeight(surface) < state->height || IOSurfaceGetWidth(surface) < state->width) {
        return;
    }

    std::lock_guard<std::mutex> lock(state->callback_mutex);
    if (state->stopped.load(std::memory_order_acquire) || !state->callback) {
        return;
    }
    state->callback(state->ctx, surface);
}

- (void)stream:(SCStream *)stream didStopWithError:(NSError *)error {
    (void)stream;
    NSLog(@"MacSCCapturer: stream stopped with error: %@", error);
}
@end

API_AVAILABLE(macos(13.0))
static void RefreshSCCapturerFilter(const std::shared_ptr<MacSCCapturerState> &state) {
    if (!state || state->stopped.load(std::memory_order_acquire)) {
        return;
    }
    if (state->refresh_in_flight.exchange(true)) {
        state->refresh_pending.store(true);
        return;
    }
    std::shared_ptr<MacSCCapturerState> capturedState = state;
    dispatch_async(capturedState->control_queue, ^{
        if (capturedState->stopped.load(std::memory_order_acquire)) {
            capturedState->refresh_in_flight.store(false);
            return;
        }
        [SCShareableContent getShareableContentExcludingDesktopWindows:NO
                                                   onScreenWindowsOnly:NO
                                                     completionHandler:^(SCShareableContent *content, NSError *error) {
            if (error || !content || capturedState->stopped.load(std::memory_order_acquire)) {
                capturedState->refresh_in_flight.store(false);
                return;
            }
            SCContentFilter *filter = BuildRustDeskSCContentFilter(content, capturedState->display_id);
            SCStream *stream = nil;
            {
                std::lock_guard<std::mutex> streamLock(capturedState->stream_mutex);
                if (!capturedState->stopped.load(std::memory_order_acquire) && capturedState->stream) {
                    stream = [(SCStream *)capturedState->stream retain];
                }
            }
            if (!filter || !stream) {
                [stream release];
                capturedState->refresh_in_flight.store(false);
                return;
            }
            [stream updateContentFilter:filter completionHandler:^(NSError *updateErr) {
                [stream release];
                if (updateErr) {
                    NSLog(@"MacSCCapturer: updateContentFilter failed: %@", updateErr);
                }
                capturedState->refresh_in_flight.store(false);
                if (capturedState->refresh_pending.exchange(false) &&
                    !capturedState->stopped.load(std::memory_order_acquire)) {
                    RefreshSCCapturerFilter(capturedState);
                }
            }];
        }];
    });
}

static void OnLocalOverlayChangedNotification(
    CFNotificationCenterRef center,
    void *observer,
    CFNotificationName name,
    const void *object,
    CFDictionaryRef userInfo
) {
    (void)center;
    (void)name;
    (void)object;
    (void)userInfo;
    if (@available(macOS 13.0, *)) {
        std::shared_ptr<MacSCCapturerState> state;
        {
            std::lock_guard<std::mutex> lock(g_activeSCCapturersMutex);
            auto it = g_activeSCCapturers.find(static_cast<MacSCCapturerState *>(observer));
            if (it != g_activeSCCapturers.end()) {
                state = it->second.lock();
            }
        }
        if (!state || state->stopped.load(std::memory_order_acquire)) {
            return;
        }
        RefreshSCCapturerFilter(state);
        std::shared_ptr<MacSCCapturerState> delayedState = state;
        dispatch_after(
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(250 * NSEC_PER_MSEC)),
            delayedState->control_queue,
            ^{
                if (!delayedState->stopped.load(std::memory_order_acquire)) {
                    RefreshSCCapturerFilter(delayedState);
                }
            }
        );
    }
}

#endif // RUSTDESK_HAS_SCREENCAPTUREKIT

extern "C" void *MacSCCapturerCreate(
    uint32_t display_id,
    size_t width,
    size_t height,
    bool show_cursor,
    int8_t queue_depth,
    MacSCFrameCallback callback,
    void *ctx
) {
#if defined(RUSTDESK_HAS_SCREENCAPTUREKIT)
    if (@available(macOS 13.0, *)) {
        if (!callback || width == 0 || height == 0) {
            return NULL;
        }
        __block SCShareableContent *capturedContent = nil;
        __block NSError *contentError = nil;
        dispatch_semaphore_t contentSem = dispatch_semaphore_create(0);
        [SCShareableContent getShareableContentExcludingDesktopWindows:NO
                                                   onScreenWindowsOnly:NO
                                                     completionHandler:^(SCShareableContent *content, NSError *error) {
            if (content) {
                capturedContent = [content retain];
            }
            if (error) {
                contentError = [error retain];
            }
            dispatch_semaphore_signal(contentSem);
        }];
        long waitRes = dispatch_semaphore_wait(
            contentSem,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC))
        );
        dispatch_release(contentSem);
        if (waitRes != 0 || contentError != nil || capturedContent == nil) {
            NSLog(@"MacSCCapturer: getShareableContent failed (timeout=%ld, err=%@)", waitRes, contentError);
            [capturedContent release];
            [contentError release];
            return NULL;
        }

        SCContentFilter *filter = BuildRustDeskSCContentFilter(capturedContent, display_id);
        [capturedContent release];
        [contentError release];
        if (!filter) {
            NSLog(@"MacSCCapturer: display %u not found in SCShareableContent", (unsigned)display_id);
            return NULL;
        }

        SCStreamConfiguration *config = [[SCStreamConfiguration alloc] init];
        config.width = width;
        config.height = height;
        config.pixelFormat = kCVPixelFormatType_32BGRA;
        config.showsCursor = show_cursor ? YES : NO;
        config.scalesToFit = YES;
        config.queueDepth = queue_depth > 0 ? queue_depth : 3;
        config.minimumFrameInterval = CMTimeMake(1, 60);

        auto state = std::make_shared<MacSCCapturerState>();
        state->display_id = display_id;
        state->width = width;
        state->height = height;
        state->callback = callback;
        state->ctx = ctx;
        state->sample_queue = dispatch_queue_create("com.carriez.rustdesk.sc.samples", DISPATCH_QUEUE_SERIAL);
        state->control_queue = dispatch_queue_create("com.carriez.rustdesk.sc.control", DISPATCH_QUEUE_SERIAL);

        RustDeskSCStreamOutput *delegate = [[RustDeskSCStreamOutput alloc] init];
        delegate->_state = state;
        SCStream *stream = [[SCStream alloc] initWithFilter:filter configuration:config delegate:delegate];
        [config release];

        NSError *addErr = nil;
        if (![stream addStreamOutput:delegate
                                type:SCStreamOutputTypeScreen
                  sampleHandlerQueue:state->sample_queue
                               error:&addErr]) {
            NSLog(@"MacSCCapturer: addStreamOutput failed: %@", addErr);
            delegate->_state.reset();
            [stream release];
            [delegate release];
            return NULL;
        }

        state->stream = stream;
        state->delegate = delegate;

        __block NSError *startErr = nil;
        dispatch_semaphore_t startSem = dispatch_semaphore_create(0);
        [stream startCaptureWithCompletionHandler:^(NSError *error) {
            if (error) {
                startErr = [error retain];
            }
            dispatch_semaphore_signal(startSem);
        }];
        long startWait = dispatch_semaphore_wait(
            startSem,
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(5 * NSEC_PER_SEC))
        );
        dispatch_release(startSem);
        if (startWait != 0 || startErr != nil) {
            NSLog(@"MacSCCapturer: startCapture failed (timeout=%ld, err=%@)", startWait, startErr);
            [startErr release];
            state->stopped.store(true);
            delegate->_state.reset();
            return NULL;
        }

        {
            std::lock_guard<std::mutex> lock(g_activeSCCapturersMutex);
            g_activeSCCapturers[state.get()] = state;
        }
        CFNotificationCenterAddObserver(
            CFNotificationCenterGetDistributedCenter(),
            state.get(),
            OnLocalOverlayChangedNotification,
            kRustDeskLocalOverlayChangedNotification,
            NULL,
            CFNotificationSuspensionBehaviorDeliverImmediately
        );

        std::shared_ptr<MacSCCapturerState> initialState = state;
        dispatch_after(
            dispatch_time(DISPATCH_TIME_NOW, (int64_t)(400 * NSEC_PER_MSEC)),
            initialState->control_queue,
            ^{
                if (!initialState->stopped.load(std::memory_order_acquire)) {
                    RefreshSCCapturerFilter(initialState);
                }
            }
        );

        return new std::shared_ptr<MacSCCapturerState>(state);
    }
#else
    (void)display_id;
    (void)width;
    (void)height;
    (void)show_cursor;
    (void)queue_depth;
    (void)callback;
    (void)ctx;
#endif
    return NULL;
}

extern "C" void MacSCCapturerDestroy(void *capturer) {
#if defined(RUSTDESK_HAS_SCREENCAPTUREKIT)
    if (!capturer) {
        return;
    }
    if (@available(macOS 13.0, *)) {
        auto *holder = static_cast<std::shared_ptr<MacSCCapturerState> *>(capturer);
        std::shared_ptr<MacSCCapturerState> state = *holder;
        delete holder;
        if (!state) {
            return;
        }
        {
            std::lock_guard<std::mutex> lock(g_activeSCCapturersMutex);
            g_activeSCCapturers.erase(state.get());
        }
        CFNotificationCenterRemoveObserver(
            CFNotificationCenterGetDistributedCenter(),
            state.get(),
            kRustDeskLocalOverlayChangedNotification,
            NULL
        );
        {
            std::lock_guard<std::mutex> lock(state->callback_mutex);
            state->stopped.store(true, std::memory_order_release);
            state->callback = NULL;
            state->ctx = NULL;
        }
        SCStream *stream = nil;
        {
            std::lock_guard<std::mutex> streamLock(state->stream_mutex);
            if (state->delegate) {
                ((RustDeskSCStreamOutput *)state->delegate)->_state.reset();
            }
            if (state->stream) {
                stream = (SCStream *)state->stream;
                state->stream = nil;
            }
        }
        if (stream) {
            dispatch_semaphore_t stopSem = dispatch_semaphore_create(0);
            [stream stopCaptureWithCompletionHandler:^(NSError *error) {
                (void)error;
                dispatch_semaphore_signal(stopSem);
            }];
            dispatch_semaphore_wait(
                stopSem,
                dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC))
            );
            dispatch_release(stopSem);
            [stream release];
        }
    }
#else
    (void)capturer;
#endif
}

// ============================================================================
// macOS Virtual Display via CoreGraphics CGVirtualDisplay (dynamic runtime lookup)
// ============================================================================
@protocol RustDeskCGVirtualDisplayModeProto <NSObject>
- (instancetype)initWithWidth:(unsigned int)width
                       height:(unsigned int)height
                  refreshRate:(double)refreshRate;
@end

@protocol RustDeskCGVirtualDisplayProto <NSObject>
- (instancetype)initWithDescriptor:(id)descriptor;
- (BOOL)applySettings:(id)settings;
@end

namespace {

struct MacVirtualDisplayEntry {
    id display = nil; // retained in MRC
    dispatch_queue_t queue = nullptr; // owned in MRC
    CGDirectDisplayID display_id = 0;
    uint32_t width = 1920;
    uint32_t height = 1080;
    bool hidpi = true;
};

std::mutex g_virtualDisplaysMutex;
std::map<uint32_t, MacVirtualDisplayEntry> g_virtualDisplays;
std::once_flag g_virtualDisplayAtExitFlag;

void ClampVirtualDisplayDimensions(uint32_t &width, uint32_t &height) {
    if (width == 0 || height == 0) {
        width = 1920;
        height = 1080;
    }
    if (width < 640) width = 640;
    if (width > 3840) width = 3840;
    if (height < 480) height = 480;
    if (height > 2160) height = 2160;
    // Keep even pixel dimensions so hardware video encoders never reject odd frames.
    width &= ~1u;
    height &= ~1u;
}

bool IsDisplayOnline(CGDirectDisplayID target) {
    if (target == 0) return false;
    CGDirectDisplayID ids[32];
    uint32_t count = 0;
    if (CGGetOnlineDisplayList(32, ids, &count) != kCGErrorSuccess) {
        return false;
    }
    for (uint32_t i = 0; i < count; ++i) {
        if (ids[i] == target) {
            return true;
        }
    }
    return false;
}

void WaitForDisplayOnlineState(CGDirectDisplayID target, bool expectedOnline, int timeoutMs) {
    if (target == 0) return;
    int waited = 0;
    while (waited < timeoutMs) {
        if (IsDisplayOnline(target) == expectedOnline) {
            return;
        }
        usleep(25000);
        waited += 25;
    }
}

id BuildVirtualDisplaySettings(uint32_t width, uint32_t height, bool hidpi) {
    Class clsSettings = NSClassFromString(@"CGVirtualDisplaySettings");
    Class clsMode = NSClassFromString(@"CGVirtualDisplayMode");
    if (!clsSettings || !clsMode) {
        return nil;
    }
    id mode = [[(id<RustDeskCGVirtualDisplayModeProto>)[clsMode alloc]
        initWithWidth:(unsigned int)width
               height:(unsigned int)height
          refreshRate:60.0] autorelease];
    if (!mode) {
        return nil;
    }
    id settings = [[[clsSettings alloc] init] autorelease];
    if (!settings) {
        return nil;
    }
    [settings setValue:@(hidpi ? 1u : 0u) forKey:@"hiDPI"];
    [settings setValue:@[mode] forKey:@"modes"];
    return settings;
}

} // namespace

extern "C" bool MacVirtualDisplayDestroyAll();

extern "C" bool MacVirtualDisplayIsSupported() {
    @autoreleasepool {
        return NSClassFromString(@"CGVirtualDisplayDescriptor") != nil &&
               NSClassFromString(@"CGVirtualDisplaySettings") != nil &&
               NSClassFromString(@"CGVirtualDisplayMode") != nil &&
               NSClassFromString(@"CGVirtualDisplay") != nil;
    }
}

extern "C" bool MacVirtualDisplayCreate(
    uint32_t slot,
    uint32_t width,
    uint32_t height,
    bool hidpi,
    uint32_t *out_display_id
) {
    @autoreleasepool {
        if (!MacVirtualDisplayIsSupported()) {
            return false;
        }
        ClampVirtualDisplayDimensions(width, height);

        std::call_once(g_virtualDisplayAtExitFlag, []() {
            std::atexit([]() { MacVirtualDisplayDestroyAll(); });
        });

        // If the slot already exists, update its mode in place.
        {
            std::lock_guard<std::mutex> lock(g_virtualDisplaysMutex);
            auto it = g_virtualDisplays.find(slot);
            if (it != g_virtualDisplays.end() && it->second.display != nil) {
                id settings = BuildVirtualDisplaySettings(width, height, hidpi);
                if (settings && [(id<RustDeskCGVirtualDisplayProto>)it->second.display applySettings:settings]) {
                    it->second.width = width;
                    it->second.height = height;
                    it->second.hidpi = hidpi;
                }
                if (out_display_id) {
                    *out_display_id = it->second.display_id;
                }
                return true;
            }
        }

        Class clsDesc = NSClassFromString(@"CGVirtualDisplayDescriptor");
        Class clsDisplay = NSClassFromString(@"CGVirtualDisplay");
        if (!clsDesc || !clsDisplay) {
            return false;
        }

        std::string queueLabel = "com.carriez.rustdesk.vdd.slot" + std::to_string(slot);
        dispatch_queue_t q = dispatch_queue_create(queueLabel.c_str(), DISPATCH_QUEUE_SERIAL);
        if (!q) {
            return false;
        }

        id desc = [[[clsDesc alloc] init] autorelease];
        if (!desc) {
            dispatch_release(q);
            return false;
        }

        NSString *name = [NSString stringWithFormat:@"RustDesk Virtual Display %u", slot];
        [desc setValue:name forKey:@"name"];
        [desc setValue:@(3840u) forKey:@"maxPixelsWide"];
        [desc setValue:@(2160u) forKey:@"maxPixelsHigh"];
        [desc setValue:[NSValue valueWithSize:NSMakeSize(600, 340)] forKey:@"sizeInMillimeters"];
        [desc setValue:@(0x5244u) forKey:@"vendorID"];
        [desc setValue:@((unsigned int)(0x1000u + slot)) forKey:@"productID"];
        [desc setValue:@((unsigned int)(100u + slot)) forKey:@"serialNum"];
        [desc setValue:[NSValue valueWithPoint:NSMakePoint(0.6400, 0.3300)] forKey:@"redPrimary"];
        [desc setValue:[NSValue valueWithPoint:NSMakePoint(0.3000, 0.6000)] forKey:@"greenPrimary"];
        [desc setValue:[NSValue valueWithPoint:NSMakePoint(0.1500, 0.0600)] forKey:@"bluePrimary"];
        [desc setValue:[NSValue valueWithPoint:NSMakePoint(0.3127, 0.3290)] forKey:@"whitePoint"];
        [desc setValue:(id)q forKey:@"queue"];

        id display = [(id<RustDeskCGVirtualDisplayProto>)[clsDisplay alloc] initWithDescriptor:desc];
        if (!display) {
            dispatch_release(q);
            return false;
        }

        CGDirectDisplayID did = (CGDirectDisplayID)[[display valueForKey:@"displayID"] unsignedIntValue];
        id settings = BuildVirtualDisplaySettings(width, height, hidpi);
        if (!settings || ![(id<RustDeskCGVirtualDisplayProto>)display applySettings:settings]) {
            [display release];
            dispatch_release(q);
            return false;
        }

        id oldDisplay = nil;
        dispatch_queue_t oldQueue = nullptr;
        {
            std::lock_guard<std::mutex> lock(g_virtualDisplaysMutex);
            auto it = g_virtualDisplays.find(slot);
            if (it != g_virtualDisplays.end()) {
                oldDisplay = it->second.display;
                oldQueue = it->second.queue;
            }
            MacVirtualDisplayEntry entry;
            entry.display = display;
            entry.queue = q;
            entry.display_id = did;
            entry.width = width;
            entry.height = height;
            entry.hidpi = hidpi;
            g_virtualDisplays[slot] = entry;
        }
        if (oldDisplay) {
            [oldDisplay release];
        }
        if (oldQueue) {
            dispatch_release(oldQueue);
        }

        WaitForDisplayOnlineState(did, true, 1200);

        if (out_display_id) {
            *out_display_id = did;
        }
        return did != 0;
    }
}

extern "C" bool MacVirtualDisplayDestroy(uint32_t slot) {
    @autoreleasepool {
        id display = nil;
        dispatch_queue_t q = nullptr;
        CGDirectDisplayID did = 0;
        {
            std::lock_guard<std::mutex> lock(g_virtualDisplaysMutex);
            auto it = g_virtualDisplays.find(slot);
            if (it == g_virtualDisplays.end()) {
                return false;
            }
            display = it->second.display;
            q = it->second.queue;
            did = it->second.display_id;
            g_virtualDisplays.erase(it);
        }
        if (display) {
            [display release];
        }
        if (q) {
            dispatch_release(q);
        }
        WaitForDisplayOnlineState(did, false, 800);
        return true;
    }
}

extern "C" bool MacVirtualDisplayDestroyAll() {
    @autoreleasepool {
        std::vector<MacVirtualDisplayEntry> removed;
        {
            std::lock_guard<std::mutex> lock(g_virtualDisplaysMutex);
            if (g_virtualDisplays.empty()) {
                return true;
            }
            removed.reserve(g_virtualDisplays.size());
            for (auto &kv : g_virtualDisplays) {
                removed.push_back(kv.second);
            }
            g_virtualDisplays.clear();
        }
        for (auto &entry : removed) {
            if (entry.display) {
                [entry.display release];
            }
            if (entry.queue) {
                dispatch_release(entry.queue);
            }
        }
        for (const auto &entry : removed) {
            WaitForDisplayOnlineState(entry.display_id, false, 800);
        }
        return true;
    }
}

extern "C" bool MacVirtualDisplaySetMode(
    uint32_t display_id,
    uint32_t width,
    uint32_t height,
    bool hidpi
) {
    @autoreleasepool {
        ClampVirtualDisplayDimensions(width, height);
        id display = nil;
        uint32_t targetSlot = 0;
        bool found = false;
        {
            std::lock_guard<std::mutex> lock(g_virtualDisplaysMutex);
            for (auto &kv : g_virtualDisplays) {
                if (kv.second.display_id == display_id && kv.second.display != nil) {
                    display = [kv.second.display retain];
                    targetSlot = kv.first;
                    found = true;
                    break;
                }
            }
        }
        if (!found || !display) {
            return false;
        }
        id settings = BuildVirtualDisplaySettings(width, height, hidpi);
        BOOL ok = settings != nil &&
                  [(id<RustDeskCGVirtualDisplayProto>)display applySettings:settings];
        [display release];
        if (!ok) {
            return false;
        }
        {
            std::lock_guard<std::mutex> lock(g_virtualDisplaysMutex);
            auto it = g_virtualDisplays.find(targetSlot);
            if (it != g_virtualDisplays.end() && it->second.display_id == display_id) {
                it->second.width = width;
                it->second.height = height;
                it->second.hidpi = hidpi;
            }
        }
        usleep(120000);
        return true;
    }
}

extern "C" bool MacVirtualDisplayIsVirtual(uint32_t display_id) {
    if (display_id == 0) return false;
    std::lock_guard<std::mutex> lock(g_virtualDisplaysMutex);
    for (const auto &kv : g_virtualDisplays) {
        if (kv.second.display_id == display_id) {
            return true;
        }
    }
    return false;
}

extern "C" bool MacVirtualDisplayGetSize(uint32_t display_id, uint32_t *width, uint32_t *height) {
    if (display_id == 0) return false;
    std::lock_guard<std::mutex> lock(g_virtualDisplaysMutex);
    for (const auto &kv : g_virtualDisplays) {
        if (kv.second.display_id == display_id) {
            if (width) *width = kv.second.width;
            if (height) *height = kv.second.height;
            return true;
        }
    }
    return false;
}
