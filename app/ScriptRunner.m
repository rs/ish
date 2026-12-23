#import "ScriptRunner.h"
#if TARGET_OS_IOS
#import "AppDelegate.h"
#import "iSH-Swift.h"
#endif
#include <sys/stat.h>
#include "kernel/calls.h"
#include "kernel/init.h"
#include "fs/poll.h"
#include "fs/proc/ish.h"

static const NSUInteger outputLimit = 64 * 1024;
static const NSTimeInterval timeLimit = 20;

// Selection, start and completion are serialized on the main queue.
static __weak id<ISHShellTerminal> selectedTerminal;
// Guest procfs callbacks access this reference under the class lock.
static ISHScriptRun *shellRun;
static ISHScriptRun *activeRun;
static uint64_t nextJobID;

@implementation ISHScriptRun {
    NSData *_script;
    NSMutableData *_output;
    void (^_completion)(NSData *, int, NSString *);
    uint64_t _jobID;
    int _pid;
    BOOL _cancelled, _finishing, _useMainShell;
    uint64_t _prompt;
    NSUInteger _readOffset;
}

static ssize_t readEOF(struct fd *fd, void *buf, size_t count) {
    return 0;
}

static ssize_t appendOutput(NSMutableData *output, const void *buf, size_t count) {
    @synchronized (output) {
        // Keep one extra byte to distinguish exact fits from overflow.
        NSUInteger n = MIN(count, outputLimit + 1 - output.length);
        if (n)
            [output appendBytes:buf length:n];
    }
    return count;
}

static ssize_t capture(struct fd *fd, const void *buf, size_t count) {
    return appendOutput((__bridge NSMutableData *)fd->data, buf, count);
}

// Only the selected login shell can consume the approved bytes, sequentially
// and once. Output may also come from its tagged descendants.
static ssize_t shellRead(uint64_t job, void *buf, size_t count, off_t off) {
    @synchronized (ISHScriptRun.class) {
        ISHScriptRun *run = shellRun;
        if (!run || run->_jobID != job || off < 0 || (NSUInteger)off != run->_readOffset)
            return _EPERM;
        NSUInteger n = MIN(count, run->_script.length - run->_readOffset);
        [run->_script getBytes:buf range:NSMakeRange(run->_readOffset, n)];
        run->_readOffset += n;
        return n;
    }
}

static ssize_t shellWrite(uint64_t job, const void *buf, size_t count) {
    @synchronized (ISHScriptRun.class) {
        if (!shellRun || shellRun->_jobID != job)
            return _EPERM;
        return appendOutput(shellRun->_output, buf, count);
    }
}

static void shellDone(uint64_t job, int status) {
    ISHScriptDidExit(job, 0, status);
}

+ (void)installShellIntegration {
    ish_script_read = shellRead;
    ish_script_write = shellWrite;
    ish_script_done = shellDone;
}

#if TARGET_OS_IOS
+ (void)refreshShortcutsOnce {
    if (@available(iOS 27.0, *)) {
        static dispatch_once_t once;
        dispatch_once(&once, ^{
            [ISHShortcutUI refresh];
        });
    }
}

+ (UIView *)shortcutsSettingsHeader {
    if (@available(iOS 27.0, *))
        return [ISHShortcutUI settingsHeader];
    return nil;
}
#endif

+ (void)selectTerminal:(id<ISHShellTerminal>)terminal {
    selectedTerminal = terminal;
}

- (BOOL)useMainShell {
    NSAssert(NSThread.isMainThread, @"Select on the main queue");
    _useMainShell = YES;
    _prompt = [selectedTerminal scriptPrompt:0 job:0];
    return _prompt != 0;
}

static int closeCapture(struct fd *fd) {
    CFRelease(fd->data);
    return 0;
}

static int ready(struct fd *fd) {
    return fd->data ? POLL_WRITE : POLL_READ;
}

static const struct fd_ops inputOps = {.read = readEOF, .poll = ready};
static const struct fd_ops outputOps = {.write = capture, .poll = ready, .close = closeCapture};

- (int)prepareShell {
    struct fd *input = adhoc_fd_create(&inputOps);
    if (!input)
        return _ENOMEM;
    input->stat.mode = S_IFIFO | 0400;
    current->files->files[0] = input;
    struct fd *output = adhoc_fd_create(&outputOps);
    if (!output)
        return _ENOMEM;
    output->data = (__bridge_retained void *)_output;
    output->flags = O_WRONLY_;
    output->stat.mode = S_IFIFO | 0200;
    current->files->files[1] = output;
    current->files->files[2] = fd_retain(output);

    // exec takes packed NUL-terminated strings. Pass the approved bytes as
    // one argument with no interpolation, temporary file or login profile.
    static const char prefix[] = "/bin/sh\0-c";
    NSMutableData *args = [NSMutableData dataWithBytes:prefix length:sizeof(prefix)];
    [args appendData:_script];
    [args appendBytes:"\0" length:2];
    const char env[] = "HOME=/root\0PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin\0"
                       "USER=root\0TERM=dumb\0LANG=C.UTF-8\0";
    return do_execve("/bin/sh", 3, args.bytes, env);
}

- (void)finish:(int)status failure:(NSString *)failure {
    NSAssert(NSThread.isMainThread, @"Finish on the main queue");
    if (activeRun != self || _finishing)
        return;
    _finishing = YES;
    if (_useMainShell) {
        @synchronized (ISHScriptRun.class) {
            if (!failure && _readOffset != _script.length)
                failure = @"The interactive shell did not read the entire script.";
            shellRun = nil;
        }
    }
    @synchronized (self) {
        _cancelled = YES;
    }
    uint64_t jobID = _jobID;
    // Do not allow a detached guest process to outlive the invocation.
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        task_cancel_job(jobID);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self deliver:status failure:failure];
        });
    });
}

- (void)deliver:(int)status failure:(NSString *)failure {
    NSData *output;
    @synchronized (_output) {
        output = [_output copy];
    }
    if (!failure && output.length > outputLimit)
        failure = @"Script output exceeded 64 KiB.";
    activeRun = nil;
    _completion(output, status, failure);
    _completion = nil;
}

void ISHScriptDidExit(uint64_t jobID, int pid, int status) {
    dispatch_async(dispatch_get_main_queue(), ^{
        ISHScriptRun *run = activeRun;
        if (run && run->_jobID == jobID && run->_pid == pid)
            [run finish:status failure:nil];
    });
}

// iSH calls pthread_exit on guest exit, so use a dedicated pthread rather
// than borrowing a thread from a dispatch queue.
static void *runShell(void *context) {
    int err;
    @autoreleasepool {
        ISHScriptRun *run = CFBridgingRelease(context);
        if (become_new_init_child() < 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [run finish:0 failure:@"Could not create an iSH process."];
            });
            return NULL;
        }
        current->thread = pthread_self();
        current->exit_signal = SIGCHLD_;
        lock(&pids_lock);
        current->job_id = run->_jobID;
        unlock(&pids_lock);
        int pid = current->pid;
        dispatch_async(dispatch_get_main_queue(), ^{
            run->_pid = pid;
        });
        err = [run prepareShell];
        if (err < 0) {
            dispatch_async(dispatch_get_main_queue(), ^{
                [run finish:0 failure:@"Could not start /bin/sh in the current iSH filesystem."];
            });
        }
        @synchronized (run) {
            if (run->_cancelled)
                err = _EINTR;
        }
    }
    if (err < 0)
        do_exit(127 << 8);
    task_run_current();
    return NULL;
}

- (void)startScript:(NSData *)script completion:(void (^)(NSData *, int, NSString *))completion {
    NSAssert(NSThread.isMainThread, @"Start on the main queue");
    if (activeRun || _jobID) {
        completion([NSData data], 0, @"Another iSH shortcut is running.");
        return;
    }
#if TARGET_OS_IOS
    if ([AppDelegate bootError] < 0 || [NSUserDefaults.standardUserDefaults boolForKey:@"recovery"]) {
        completion([NSData data], 0, @"Open iSH and check the filesystem before trying again.");
        return;
    }
#endif
    BOOL cancelled;
    @synchronized (self) {
        cancelled = _cancelled;
    }
    if (cancelled) {
        completion([NSData data], 0, @"Script cancelled.");
        return;
    }
    activeRun = self;
    _completion = [completion copy];
    _jobID = ++nextJobID;
    _output = [NSMutableData data];
    _script = [script copy];
    if (!_script.length || _script.length > 4096 || memchr(_script.bytes, 0, _script.length)) {
        [self finish:0 failure:@"Invalid script."];
        return;
    }
    if (_useMainShell) {
        @synchronized (ISHScriptRun.class) {
            shellRun = self;
        }
        if (!_prompt || ![selectedTerminal scriptPrompt:_prompt job:_jobID]) {
            [self finish:0 failure:@"The main shell changed or is busy. Review the script again at an empty prompt."];
            return;
        }
    } else {
        pthread_t thread;
        void *context = (__bridge_retained void *)self;
        if (pthread_create(&thread, NULL, runShell, context) != 0) {
            CFRelease(context);
            [self finish:0 failure:@"Could not start the iSH worker."];
            return;
        }
        pthread_detach(thread);
    }
    __weak ISHScriptRun *weakSelf = self;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeLimit * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [weakSelf finish:0 failure:@"Script timed out after 20 seconds."];
    });
}

- (void)cancel {
    @synchronized (self) {
        _cancelled = YES;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [self finish:0 failure:@"Script cancelled."];
    });
}

@end
