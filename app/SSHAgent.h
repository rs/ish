#import <Foundation/Foundation.h>

// AppDelegate is compiled in libiSHApp before the app's generated Swift
// header is available. The app target implements this in SSHAgentUI.swift.
@interface ISHSSHAgent : NSObject
+ (BOOL)installForRoot:(NSURL *)root;
+ (BOOL)acceptSocket:(int32_t)fd;
@end
