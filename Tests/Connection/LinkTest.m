// Mac test of LocalLink.m: the extension's sender and the app's receiver in one process (Scripts/test-connection.sh).
#import <Foundation/Foundation.h>
#import "LocalLink.h"
#include <stdatomic.h>
#include <unistd.h>

static _Atomic uint64_t gIO = 0;
static MDPLinkEvent gEv[8192];
static int gN = 0;
static int gFail = 0;
static float gNext = 1;          // next counter value to push
static float gExpect = 1;        // next counter value expected back
static uint64_t gFramesBack = 0;
static int gReleases = 0;

#define CHECK(cond, ...) do { if (cond) { printf("  ok   "); } else { printf("  FAIL "); gFail++; } printf(__VA_ARGS__); printf("\n"); } while (0)

static void drain(void) {
    gN += (int)[MDPLinkReceiver.shared drainEvents:gEv + gN max:8192 - gN];
}

static void readBack(void) {
    float buf[2048 * 2];
    for (;;) {
        uint32_t avail = MDPLinkReceiver.shared.bufferedFrames;
        if (avail == 0) break;
        uint32_t n = avail > 2048 ? 2048 : avail;
        uint32_t got = [MDPLinkReceiver.shared readInterleaved:buf frames:n];
        for (uint32_t i = 0; i < got; i++) {
            float l = buf[2 * i], r = buf[2 * i + 1];
            if (l != gExpect || r != -l) {
                if (gFail < 50) printf("  FAIL audio frame %llu: got %g/%g, expected %g\n",
                                       (unsigned long long)gFramesBack, l, r, gExpect);
                gFail++;
                gExpect = l;   // resync to what came, to report each break once
            }
            gExpect += 1;
            gFramesBack++;
        }
        if (got == 0) break;
    }
}

static void pushFrames(int frames) {
    float buf[4800 * 2];
    while (frames > 0) {
        int n = frames > 4800 ? 4800 : frames;
        for (int i = 0; i < n; i++) { buf[2 * i] = gNext; buf[2 * i + 1] = -gNext; gNext += 1; }
        [MDPLinkSender.shared pushInterleaved:buf frames:(uint32_t)n channels:2];
        atomic_fetch_add(&gIO, (uint64_t)n);
        frames -= n;
    }
}

/// Runs the main run loop for `s` seconds, draining events and audio every 10 ms; while
/// `audio`, pushes 480 frames per 10 ms like the extension's IO thread.
static void run(double s, BOOL audio) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:s];
    while ([end timeIntervalSinceNow] > 0) {
        if (audio) pushFrames(480);
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
        drain();
        readBack();
    }
}

static int count(int from, uint32_t kind, int state) {
    int c = 0;
    for (int i = from; i < gN; i++)
        if (gEv[i].kind == kind && (state < 0 || (int)gEv[i].state == state)) c++;
    return c;
}

static int firstIndex(int from, uint32_t kind, int state) {
    for (int i = from; i < gN; i++)
        if (gEv[i].kind == kind && (state < 0 || (int)gEv[i].state == state)) return i;
    return -1;
}

int main(void) {
    @autoreleasepool {
        MDPLinkReceiver *rx = MDPLinkReceiver.shared;
        MDPLinkSender *tx = MDPLinkSender.shared;
        uint32_t pid = (uint32_t)getpid();

        printf("1. connect and report 'activated'\n");
        CHECK([rx start], "receiver listening");
        tx.ioFrames = ^uint64_t { return atomic_load(&gIO); };
        tx.onRelease = ^{ gReleases++; };
        [tx setState:MDPLinkStateActivated flags:0 graceMs:0];
        [tx start];
        int m = gN;
        run(0.3, NO);
        int ci = firstIndex(m, MDPLinkEventConnected, -1), si = firstIndex(m, MDPLinkEventStatus, MDPLinkStateActivated);
        CHECK(ci >= 0 && si > ci, "connected, then status 'activated' (events %d, %d)", ci, si);
        CHECK(si >= 0 && gEv[si].pid == pid && gEv[si].flags == 0, "status carries pid %u, flags 0", si >= 0 ? gEv[si].pid : 0);
        CHECK(rx.hasPeer, "receiver has the peer");

        printf("2. audio with heartbeats in between (2 s)\n");
        m = gN;
        [tx setState:MDPLinkStateDelivering flags:0 graceMs:0];
        run(2.0, YES);
        run(0.2, NO);
        int beats = count(m, MDPLinkEventStatus, MDPLinkStateDelivering);
        CHECK(beats >= 4 && beats <= 6, "%d 'delivering' statuses in 2.2 s (change + heartbeat every 0.5 s)", beats);
        CHECK(gFramesBack == (uint64_t)(gNext - 1), "all %llu frames back, in order (pushed %.0f)",
              (unsigned long long)gFramesBack, gNext - 1);
        int last = -1;
        for (int i = m; i < gN; i++) if (gEv[i].kind == MDPLinkEventStatus) last = i;
        CHECK(last >= 0 && gEv[last].ioFrames > 80000, "heartbeat carries the frame count (%llu)",
              last >= 0 ? (unsigned long long)gEv[last].ioFrames : 0ull);

        printf("3. release request reaches the extension\n");
        CHECK([rx sendRelease], "sendRelease");
        run(0.2, NO);
        CHECK(gReleases == 1, "onRelease called once (%d)", gReleases);

        printf("4. quit: 'deactivated' with the grace, then the link closes\n");
        m = gN;
        [tx setState:MDPLinkStateDeactivated flags:0 graceMs:2000];
        [tx stop];
        run(0.3, NO);
        int di = firstIndex(m, MDPLinkEventStatus, MDPLinkStateDeactivated), xi = firstIndex(m, MDPLinkEventDisconnected, -1);
        CHECK(di >= 0 && xi > di, "'deactivated' (event %d) before 'disconnected' (event %d)", di, xi);
        CHECK(di >= 0 && gEv[di].graceMs == 2000, "grace 2000 ms (%u)", di >= 0 ? gEv[di].graceMs : 0);
        CHECK(!rx.hasPeer, "receiver has no peer");

        printf("5. the ending process is chosen again (stale)\n");
        m = gN;
        [tx setState:MDPLinkStateActivated flags:MDP_LINK_FLAG_STALE graceMs:0];
        [tx start];
        run(0.3, NO);
        si = firstIndex(m, MDPLinkEventStatus, MDPLinkStateActivated);
        CHECK(firstIndex(m, MDPLinkEventConnected, -1) >= 0 && si >= 0 && gEv[si].flags == MDP_LINK_FLAG_STALE,
              "reconnected, 'activated' with the stale flag");
        float before = gNext;
        gExpect = gNext;   // the sender starts from what's pushed after it connected
        run(0.5, YES);
        run(0.1, NO);
        CHECK(gExpect == gNext, "audio continues on the new connection (%.0f frames)", gNext - before);

        printf("6. no peer for 3.5 s: the listener probe must not see a healthy socket as broken\n");
        m = gN;
        [tx setState:MDPLinkStateDeactivated flags:0 graceMs:2000];
        [tx stop];
        run(3.5, NO);
        [rx checkListener];
        run(0.2, NO);
        CHECK(count(m, MDPLinkEventListenerRebuilt, -1) == 0, "no rebuild (%d)", count(m, MDPLinkEventListenerRebuilt, -1));
        CHECK(rx.listening, "still listening");

        printf("7. receiver stop + start right after (queued on its own queue)\n");
        [rx stop];
        CHECK([rx start], "start right after stop opens it again");
        m = gN;
        [tx setState:MDPLinkStateIdle flags:0 graceMs:0];
        [tx start];
        run(0.3, NO);
        CHECK(firstIndex(m, MDPLinkEventStatus, MDPLinkStateIdle) >= 0, "the sender connects to the new socket");

        printf("8. more than 64 events between drains: the newest 64 are kept\n");
        [tx stop];
        run(0.2, NO);
        for (int i = 0; i < 40; i++) {
            [tx setState:MDPLinkStateActivated flags:0 graceMs:0];
            [tx start];
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.04]];
            [tx stop];
            [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.2]];
        MDPLinkEvent tmp[200];
        NSInteger got = [rx drainEvents:tmp max:200];
        CHECK(got == 64, "drained %ld", (long)got);
        CHECK(got > 0 && tmp[got - 1].kind == MDPLinkEventDisconnected, "the last one is the last disconnect");
        BOOL ordered = YES;
        for (NSInteger i = 1; i < got; i++) if (tmp[i].uptime < tmp[i - 1].uptime) ordered = NO;
        CHECK(ordered, "oldest first");
        CHECK([rx drainEvents:tmp max:200] == 0, "empty afterwards");

        printf("9. quit before the link was ever up: stop connects to say it\n");
        run(0.1, NO);
        drain(); m = gN;
        [tx setState:MDPLinkStateFailed flags:0 graceMs:2000];
        [tx stop];
        run(0.3, NO);
        int fi = firstIndex(m, MDPLinkEventStatus, MDPLinkStateFailed);
        CHECK(firstIndex(m, MDPLinkEventConnected, -1) >= 0 && fi >= 0 && gEv[fi].graceMs == 2000
              && firstIndex(m, MDPLinkEventDisconnected, -1) > fi, "connected, 'failed' with the grace, closed");

        printf("\n%s (%d failures)\n", gFail ? "FAILED" : "ALL PASSED", gFail);
        return gFail ? 1 : 0;
    }
}
