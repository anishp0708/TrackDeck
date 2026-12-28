//
//  MultitouchBridge.h
//  TrackpadVolume
//
//  Bridging header: C declarations for Apple's private MultitouchSupport framework.
//  The framework is loaded at runtime with dlopen/dlsym (see TrackpadReader.swift);
//  nothing here links against it. Declaring the touch struct in C guarantees the
//  memory layout matches what the framework writes.
//

#ifndef MultitouchBridge_h
#define MultitouchBridge_h

#include <stdint.h>
#include <stddef.h>
#include <CoreFoundation/CoreFoundation.h>

typedef struct {
    float x;
    float y;
} MTPoint;

typedef struct {
    MTPoint position;
    MTPoint velocity;
} MTVector;

/// One finger contact, as delivered by MultitouchSupport (96 bytes on 64-bit).
typedef struct {
    int32_t frame;
    double timestamp;
    int32_t identifier;     // stable ID for this finger while it stays down
    int32_t state;          // see MTTouchState below
    int32_t fingerID;
    int32_t handID;
    MTVector normalized;    // position 0...1; y = 0 is the edge nearest the user
    float size;
    int32_t unknown1;
    float angle;
    float majorAxis;
    float minorAxis;
    MTVector absolute;      // millimetres
    int32_t unknown2;
    int32_t unknown3;
    float density;
} MTTouch;

/// Contact states reported in MTTouch.state.
enum {
    MTTouchStateNotTracking   = 0,
    MTTouchStateStartInRange  = 1,
    MTTouchStateHoverInRange  = 2,
    MTTouchStateMakeTouch     = 3,
    MTTouchStateTouching      = 4,
    MTTouchStateBreakTouch    = 5,
    MTTouchStateLingerInRange = 6,
    MTTouchStateOutOfRange    = 7
};

// Compile-time layout checks: the build fails if the struct is not laid out as expected.
_Static_assert(sizeof(MTTouch) == 96, "MTTouch must be 96 bytes");
_Static_assert(offsetof(MTTouch, timestamp) == 8, "MTTouch.timestamp offset");
_Static_assert(offsetof(MTTouch, identifier) == 16, "MTTouch.identifier offset");
_Static_assert(offsetof(MTTouch, state) == 20, "MTTouch.state offset");
_Static_assert(offsetof(MTTouch, normalized) == 32, "MTTouch.normalized offset");
_Static_assert(offsetof(MTTouch, absolute) == 68, "MTTouch.absolute offset");
_Static_assert(offsetof(MTTouch, density) == 92, "MTTouch.density offset");

typedef void *MTDeviceRef;

/// Called on a private background thread for every touch frame.
typedef int (*MTContactCallbackFunction)(MTDeviceRef device,
                                         MTTouch *touches,
                                         int32_t numTouches,
                                         double timestamp,
                                         int32_t frame);

// Function pointer types for the symbols looked up with dlsym.
typedef CFMutableArrayRef (*MTDeviceCreateListFunction)(void);
typedef void (*MTRegisterContactFrameCallbackFunction)(MTDeviceRef device,
                                                       MTContactCallbackFunction callback);
typedef void (*MTUnregisterContactFrameCallbackFunction)(MTDeviceRef device,
                                                         MTContactCallbackFunction callback);
typedef int32_t (*MTDeviceStartFunction)(MTDeviceRef device, int32_t mode);
typedef int32_t (*MTDeviceStopFunction)(MTDeviceRef device);
/// Physical sensor size in hundredths of a millimetre. Returns 0 on success.
typedef int32_t (*MTDeviceGetSensorSurfaceDimensionsFunction)(MTDeviceRef device,
                                                              int32_t *width,
                                                              int32_t *height);

#endif /* MultitouchBridge_h */
