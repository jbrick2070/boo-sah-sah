#import <Foundation/Foundation.h>
// Verification-only read of this task's registered-port names; never registers ports.
#ifdef __cplusplus
extern "C" {
#endif
NSArray<NSNumber*>* _Nullable CleanRegisteredPortsSnapshot(void);
#ifdef __cplusplus
}
#endif
