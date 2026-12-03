#ifndef _TRUSTCACHE_API_H_
#define _TRUSTCACHE_API_H_

#include <stdint.h>
#include <mach/kern_return.h>
#include <mach/boolean.h>
#include <uuid/uuid.h>

/* Sizes */
#define kUUIDSize 16
#define kTCEntryHashSize 20

/* Capabilities / types */
typedef uint64_t TCCapabilities_t;
typedef uint32_t TCType_t;
typedef uint32_t TCQueryType_t;

/* Opaque-but-complete runtime structures */
typedef struct _TrustCache {
    uint8_t _reserved;
} TrustCache_t;

typedef struct _TrustCacheRuntime {
    uint8_t _reserved;
    boolean_t allowSecondStaticTC;
    boolean_t allowEngineeringTC;
} TrustCacheRuntime_t;

typedef struct _TrustCacheMutableRuntime {
    uint8_t _reserved;
} TrustCacheMutableRuntime_t;

typedef struct _TrustCacheQueryToken {
    uint8_t _reserved;
} TrustCacheQueryToken_t;

/* Return value with component/error/uniqueError */
typedef struct {
    uint32_t component;
    uint32_t error;
    uint32_t uniqueError;
} TCReturn_t;

/* Capabilities */
#define kTCCapabilityNone 0

/* Return codes */
#define kTCReturnSuccess 0
#define kTCReturnError 1
#define kTCReturnNotFound 2
#define kTCReturnDuplicate 3

/* Query types */
#define kTCQueryTypeAll 0
#define kTCQueryTypeTotal 1

/* Trust cache types */
#define kTCTypeInvalid 0
#define kTCTypeStatic 1
#define kTCTypeEngineering 2
#define kTCTypeLegacy 3
#define kTCTypeCryptex1BootOS 4
#define kTCTypeLTRS 5
#define kTCTypeCryptex1BootApp 6
#define kTCTypeTotal 7
#define kTCTypeDTRS 10

#define trustCacheInitializeRuntime(...) ((void)0)

#endif /* _TRUSTCACHE_API_H_ */
