// Mac test for the link's "app gone" detection and its fresh start on a new connection.
// Run: bash Scripts/test-link.sh
// It runs the parts (gone, clean, repair, lasted) at the same time, each built with its own ports.
// The app side runs in a child process that is SIGKILLed, as a force quit does.
#import <Foundation/Foundation.h>
#import <signal.h>
#import <spawn.h>
#import <sys/socket.h>
#import <netinet/in.h>
#import <arpa/inet.h>
#import <stdatomic.h>
#import <fcntl.h>
#import "LocalLink.h"

static int failures = 0;
#define CHECK(c, ...) do { if (!(c)) { failures++; printf("FAIL: "); printf(__VA_ARGS__); printf("\n"); } \
                           else { printf("ok: "); printf(__VA_ARGS__); printf("\n"); } } while (0)

static void runFor(double s) { CFRunLoopRunInMode(kCFRunLoopDefaultMode, s, false); }

static const char *selfPath;

/// Breaks this process's listening socket on `port` as iOS does when it suspends the app: the
/// descriptor stays, but nothing can connect and the owner isn't told. NO if there is none.
static BOOL breakListener(uint16_t port) {
    for (int fd = 3; fd < 256; fd++) {
        struct sockaddr_in a; socklen_t l = sizeof(a);
        struct sockaddr_in peer; socklen_t pl = sizeof(peer);
        if (getsockname(fd, (struct sockaddr *)&a, &l) != 0 || a.sin_family != AF_INET || ntohs(a.sin_port) != port) continue;
        if (getpeername(fd, (struct sockaddr *)&peer, &pl) == 0) continue;   // a connection, not the listener
        int null = open("/dev/null", O_RDWR);
        dup2(null, fd);
        close(null);
        return YES;
    }
    return NO;
}

/// Connects to `port` once; YES if something accepted.
static BOOL canConnect(uint16_t port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(port) };
    inet_pton(AF_INET, MDP_LINK_HOST, &a.sin_addr);
    BOOL ok = connect(fd, (struct sockaddr *)&a, sizeof(a)) == 0;
    close(fd);
    return ok;
}

/// The app: this binary run with "app", a receiver that reads what arrives until it is killed.
/// (A fresh process: forking after GCD has started leaves the child's dispatch unusable.)
static int runApp(void) {
    if (![MDPLinkReceiver.shared start]) return 2;
    float buf[512];
    for (;;) { [MDPLinkReceiver.shared readInterleaved:buf frames:256]; usleep(5000); }
}

static pid_t startApp(void) {
    pid_t pid;
    char *args[] = { (char *)selfPath, "app", NULL };
    posix_spawn(&pid, selfPath, NULL, NULL, args, NULL);
    usleep(300000);
    return pid;
}

static _Atomic int pushing;
static void startPushing(void) {
    atomic_store(&pushing, 1);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), ^{
        float buf[2 * 480];
        for (int i = 0; i < 2 * 480; i++) buf[i] = 0.25f;
        while (atomic_load(&pushing)) { [MDPLinkSender.shared pushInterleaved:buf frames:480 channels:2]; usleep(10000); }
    });
}

/// Kills the app after a second of link, then waits for onAppGone; returns seconds, or -1.
static double killAndTime(BOOL withAudio) {
    __block double goneAt = -1;
    pid_t app = startApp();
    MDPLinkSender *s = MDPLinkSender.shared;
    __block CFAbsoluteTime killedAt = 0;
    s.onAppGone = ^{ goneAt = CFAbsoluteTimeGetCurrent() - killedAt; };
    [s start];
    if (withAudio) startPushing();
    runFor(1.0);
    CHECK(s.connected, "%s: connected to the app", withAudio ? "playing" : "idle");
    killedAt = CFAbsoluteTimeGetCurrent();
    kill(app, SIGKILL);
    waitpid(app, NULL, 0);
    for (int i = 0; i < 40 && goneAt < 0; i++) runFor(0.1);
    atomic_store(&pushing, 0);
    [s stop];
    runFor(0.3);
    return goneAt;
}

int main(int argc, char **argv) {
    @autoreleasepool {
        selfPath = argv[0];
        if (argc > 1 && strcmp(argv[1], "app") == 0) return runApp();
        signal(SIGPIPE, SIG_DFL);   // as in the extension: a SIGPIPE would end this process

        const char *part = argc > 1 ? argv[1] : "all";
        #define PART(name) if (strcmp(part, "all") == 0 || strcmp(part, name) == 0)
        MDPLinkReceiver *rx = MDPLinkReceiver.shared;

        PART("gone") {
        double t = killAndTime(YES);
        CHECK(t > 0.5 && t < 2.0, "playing: app gone reported %.2f s after the kill (sender alive)", t);
        t = killAndTime(NO);
        CHECK(t > 0.5 && t < 2.0, "idle: app gone reported %.2f s after the kill", t);

        // A live app is never reported gone.
        __block BOOL gone = NO;
        pid_t app = startApp();
        MDPLinkSender.shared.onAppGone = ^{ gone = YES; };
        [MDPLinkSender.shared start];
        runFor(2.5);
        CHECK(!gone && MDPLinkSender.shared.connected, "live app: not reported gone");
        [MDPLinkSender.shared stop];
        kill(app, SIGKILL); waitpid(app, NULL, 0);
        runFor(0.3);
        }

        PART("clean") {
        // A new connection starts clean: the old one's unread tail is skipped.
        CHECK([rx start], "receiver listening");
        int fd = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in a = { .sin_family = AF_INET, .sin_port = htons(MDP_LINK_PORT) };
        inet_pton(AF_INET, MDP_LINK_HOST, &a.sin_addr);
        connect(fd, (struct sockaddr *)&a, sizeof(a));
        uint8_t chunk[12 + 400 * 4];
        uint64_t magic = 0x45544c4b31303031ull; uint32_t count = 400;
        memcpy(chunk, &magic, 8); memcpy(chunk + 8, &count, 4);
        for (int i = 0; i < 400; i++) { float v = 0.9f; memcpy(chunk + 12 + i * 4, &v, 4); }
        send(fd, chunk, sizeof(chunk), 0);
        runFor(0.2);
        CHECK(rx.bufferedFrames == 200, "old connection: 200 frames waiting (%u)", rx.bufferedFrames);
        close(fd);
        runFor(0.2);
        fd = socket(AF_INET, SOCK_STREAM, 0);
        connect(fd, (struct sockaddr *)&a, sizeof(a));
        runFor(0.2);
        CHECK(rx.bufferedFrames == 0, "new connection: the old tail is gone (%u)", rx.bufferedFrames);
        for (int i = 0; i < 400; i++) { float v = 0.1f; memcpy(chunk + 12 + i * 4, &v, 4); }
        send(fd, chunk, sizeof(chunk), 0);
        runFor(0.2);
        float out[400];
        uint32_t got = [rx readInterleaved:out frames:200];
        CHECK(got == 200 && out[0] == 0.1f && out[399] == 0.1f, "reads only the new samples (%u, %.2f)", got, out[0]);
        close(fd);
        [rx stop];
        runFor(0.3);

        // Presence: the extension offers Audiomaxxer only while the app runs.
        CHECK(!MDPAppIsRunning(), "presence: no app, not running");
        pid_t app = startApp();
        CHECK(MDPAppIsRunning(), "presence: app running");
        BOOL all = YES;
        for (int i = 0; i < 60; i++) { all = all && MDPAppIsRunning(); usleep(2000); }
        CHECK(all, "presence: 60 quick checks all answered (backlog never fills)");
        kill(app, SIGKILL); waitpid(app, NULL, 0);
        usleep(100000);
        CHECK(!MDPAppIsRunning(), "presence: app force quit, not running");

        // A presence check is never taken for the extension's link.
        CHECK([rx start], "receiver listening again");
        runFor(0.2);
        CHECK(MDPAppIsRunning(), "presence: in-process receiver answers");
        BOOL everPeer = NO;
        for (int i = 0; i < 20; i++) { MDPAppIsRunning(); runFor(0.005); everPeer = everPeer || rx.hasPeer; }
        CHECK(!everPeer, "presence checks never show as the extension connected");
        [rx stop];
        runFor(0.3);
        }

        // Suspended by iOS: the listening sockets are dead without a sign; they are opened again.
        __block int repairs = 0;
        __block BOOL lastOK = NO;
        rx.onListenerRepair = ^(int err, BOOL reopened) { repairs++; lastOK = reopened; };
        PART("repair") {
        CHECK([rx start], "repair: receiver listening");
        runFor(3.5);
        [rx checkListener];
        runFor(0.2);
        CHECK(repairs == 0 && rx.listening, "repair: healthy sockets are left alone (%d)", repairs);
        CHECK(breakListener(MDP_LINK_PORT) && !canConnect(MDP_LINK_PORT), "repair: link socket broken");
        runFor(3.0);
        CHECK(repairs > 0 && lastOK && canConnect(MDP_LINK_PORT), "repair: link socket opened again (%d reports)", repairs);
        runFor(0.2);
        CHECK(breakListener(MDP_PRESENCE_PORT) && !MDPAppIsRunning(), "repair: presence socket broken");
        [rx checkListener];
        runFor(0.2);
        CHECK(MDPAppIsRunning(), "repair: presence socket opened again at once by checkListener");
        [rx stop];
        runFor(0.3);
        }

        PART("lasted") {
        // One that lasted 10 s is replaced at once.
        CHECK([rx start], "lasted: receiver listening");
        runFor(10.5);
        repairs = 0;
        CHECK(breakListener(MDP_LINK_PORT), "repair: link socket broken after 10 s");
        [rx checkListener];
        runFor(0.2);
        CHECK(repairs == 1 && lastOK && canConnect(MDP_LINK_PORT), "repair: opened again at once (%d report)", repairs);
        // The connection and the socket break together, as on suspension; the sender comes back.
        [MDPLinkSender.shared start];
        runFor(0.5);
        CHECK(rx.hasPeer && MDPLinkSender.shared.connected, "repair: extension connected");
        [MDPLinkSender.shared stop];
        runFor(0.2);
        CHECK(!rx.hasPeer && rx.listening, "repair: extension gone, still listening");
        [MDPLinkSender.shared start];
        runFor(0.5);
        CHECK(rx.hasPeer, "repair: extension connects again");
        [MDPLinkSender.shared stop];
        runFor(0.2);
        // Stop, then start straight away.
        [rx stop];
        CHECK([rx start], "start right after stop");
        runFor(0.2);
        CHECK(MDPAppIsRunning() && canConnect(MDP_LINK_PORT), "both sockets answer after it");
        [rx stop];
        runFor(0.3);
        }

        printf(failures ? "%d FAILED\n" : "all passed\n", failures);
        return failures ? 1 : 0;
    }
}
