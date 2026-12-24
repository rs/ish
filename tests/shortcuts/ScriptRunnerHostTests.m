#import "app/ScriptRunner.h"
#include "fs/real.h"
#include "fs/tty.h"
#include "fs/devices.h"
#include "kernel/calls.h"
#include "kernel/init.h"

static void check(BOOL condition, const char *description) {
    if (!condition) {
        fprintf(stderr, "FAIL %s\n", description);
        exit(1);
    }
    printf("PASS %s\n", description);
}

static void pump(void) {
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}

static _Atomic bool readPrompt;
static int discard(struct tty *tty, const void *buf, size_t len, bool blocking) {
    if (len == 4 && !memcmp(buf, "test", 4))
        readPrompt = true;
    return (int)len;
}
static const struct tty_driver_ops ops = {.write = discard};
DEFINE_TTY_DRIVER(console, &ops, TTY_CONSOLE_MAJOR, 64);
static struct tty_driver driver = {.ops = &ops};

@interface TestTerminal : NSObject <ISHShellTerminal>
@property struct tty *tty;
@end
@implementation TestTerminal
- (uint64_t)scriptPrompt:(uint64_t)expected job:(uint64_t)job {
    return tty_shell_prompt(self.tty, expected, job);
}
@end

static void onExit(struct task *task, int code) {
    if (task->job_id)
        ISHScriptDidExit(task->job_id, task->job_shell ? 0 : task->tgid, code);
}

static void input(TestTerminal *term, const char *keys) {
    if (tty_input(term.tty, keys, strlen(keys), false) != strlen(keys))
        abort();
    pump();
}

static ISHScriptRun *atPrompt(void) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    ISHScriptRun *runner = [ISHScriptRun new];
    while (![runner useMainShell]) {
        if (deadline.timeIntervalSinceNow <= 0) {
            fprintf(stderr, "No fresh prompt\n");
            exit(1);
        }
        pump();
    }
    return runner;
}

static TestTerminal *loginShell(void) {
    // Match the iOS launch path with a real guest login and a disposable tty.
    [ISHScriptRun installShellIntegration];
    tty_drivers[TTY_CONSOLE_MAJOR] = &console;
    check(become_new_init_child() == 0, "login child");
    TestTerminal *term = [TestTerminal new];
    term.tty = pty_open_fake(&driver);
    check(!IS_ERR(term.tty), "pseudo terminal");
    char path[40];
    snprintf(path, sizeof(path), "/dev/pts/%d", term.tty->num);
    check(create_stdio(path, TTY_PSEUDO_SLAVE_MAJOR, term.tty->num) == 0, "terminal descriptors");
    const char args[] = "/bin/login\0-p\0-f\0root\0";
    const char env[] = "TERM=xterm-256color\0PATH=/sbin:/usr/sbin:/bin:/usr/bin\0"
                       "USER=root\0LOGNAME=root\0ENV=/proc/ish/interactive\0";
    check(do_execve("/bin/login", 4, args, env) == 0, "login");
    task_start(current);
    current = NULL;
    [ISHScriptRun selectTerminal:term];
    atPrompt();
    input(term, "\033[1;1R"); // xterm cursor reply
    return term;
}

static NSString *execute(ISHScriptRun *runner, NSString *script, int expected, BOOL cancel) {
    __block NSString *result;
    [runner startScript:[script dataUsingEncoding:NSUTF8StringEncoding]
             completion:^(NSData *output, int status, NSString *failure) {
        if (expected >= 0)
            check(!failure && status == (expected << 8), "script exit status");
        else
            check(failure != nil, "script rejected or stopped");
        result = failure ?: [[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding];
    }];
    if (cancel)
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC / 10),
                       dispatch_get_main_queue(), ^{ [runner cancel]; });
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:26];
    while (!result && deadline.timeIntervalSinceNow > 0)
        pump();
    if (!result)
        abort();
    return result;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        check(argc == 2 && mount_root(&fakefs, argv[1]) == 0 && become_first_process() == 0,
              "disposable Alpine root");
        create_some_device_nodes();
        exit_hook = onExit;
        do_mount(&procfs, "proc", "/proc", "", 0);
        do_mount(&devptsfs, "devpts", "/dev/pts", "", 0);
        check([execute([ISHScriptRun new], @"printf out; printf err >&2; exit 7", 7, NO)
               isEqual:@"outerr"], "merged output");
        check([execute([ISHScriptRun new], @"yes X | head -c 70000", -1, NO)
               containsString:@"64 KiB"], "output limit");
        check([execute([ISHScriptRun new], @"sleep 30", -1, YES)
               containsString:@"cancelled"], "separate shell cancellation");
        NSString *pid = execute([ISHScriptRun new], @"sleep 30 & printf %d $!", 0, NO);
        usleep(300000);
        check(pid.intValue > 1 && [execute([ISHScriptRun new],
               [NSString stringWithFormat:@"kill -0 %d 2>/dev/null || echo dead", pid.intValue], 0, NO)
               isEqual:@"dead\n"], "detached child cleaned up");

        check(![[ISHScriptRun new] useMainShell], "no fallback without a terminal");
        TestTerminal *term = loginShell();
        ISHScriptRun *stale = atPrompt();
        input(term, "unfinished\014"); // Ctrl-L redraw must not rearm the prompt
        check(![[ISHScriptRun new] useMainShell], "partial input and redraw");
        input(term, "\025\n");
        atPrompt();
        check([execute(stale, @"export STALE=bad", -1, NO) containsString:@"changed"],
              "prompt replaced during confirmation");
        input(term, "sleep 1\n");
        check(![[ISHScriptRun new] useMainShell], "foreground program");
        atPrompt();
        input(term, "read -p 'test' value\n");
        for (int i = 0; i < 100 && !readPrompt; i++)
            pump();
        check(readPrompt && ![[ISHScriptRun new] useMainShell], "read builtin");
        input(term, "\n");
        atPrompt();
        input(term, "echo 'test\n");
        check(![[ISHScriptRun new] useMainShell], "continuation prompt");
        input(term, "'\n");
        check([execute(atPrompt(), @"cd /tmp\nexport SAVED=ok\nprintf err >&2; false", 1, NO)
               isEqual:@"err"], "main shell stderr and failure");
        check([execute(atPrompt(), @"printf '%s:%s' \"$PWD\" \"$SAVED$STALE\"", 0, NO)
               isEqual:@"/tmp:ok"], "directory and export persist");
        NSString *longScript = [@"/bin/echo " stringByPaddingToLength:4096 withString:@"x" startingAtIndex:0];
        check(execute(atPrompt(), longScript, 0, NO).length == 4087, "multiple script reads");
        check([execute(atPrompt(), @"sleep 30; export SAVED=bad", -1, YES)
               containsString:@"cancelled"], "main shell cancellation");
        check([execute(atPrompt(), @"sleep 60", -1, NO)
               containsString:@"timed out"], "automatic timeout");
        check([execute(atPrompt(), @"printf %s \"$SAVED\"", 0, NO)
               isEqual:@"ok"], "same shell survives cancellation and timeout");
    }
}
