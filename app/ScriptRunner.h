#import <Foundation/Foundation.h>

@class UIView;

NS_ASSUME_NONNULL_BEGIN

@protocol ISHShellTerminal <NSObject>
- (uint64_t)scriptPrompt:(uint64_t)expected job:(uint64_t)job;
@end

// One instance per approved invocation. No shell is started by initialization.
@interface ISHScriptRun : NSObject
+ (void)installShellIntegration;
#if TARGET_OS_IOS
+ (void)refreshShortcutsOnce;
+ (nullable UIView *)shortcutsSettingsHeader;
#endif
+ (void)selectTerminal:(nullable id<ISHShellTerminal>)terminal;
- (BOOL)useMainShell;
- (void)startScript:(NSData *)script
         completion:(void (^)(NSData *output, int status, NSString *_Nullable failure))completion;
- (void)cancel;
@end

// Also called by the exit hook under pids_lock. PID zero denotes the
// interactive shell, which normally reports status without exiting.
void ISHScriptDidExit(uint64_t jobID, int pid, int status);

NS_ASSUME_NONNULL_END
