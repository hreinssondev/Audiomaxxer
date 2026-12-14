//  Adapted for Audiomaxxer from ios27-media-device-passthrough by satomasahiro2005
//  (https://github.com/satomasahiro2005/ios27-media-device-passthrough, MIT-0).
//  The original Japanese notes are kept: they record what was verified on device.

//  LocalLink.m
//  BSD ソケットで書いてある。Network.framework だと拡張側の制約が読みにくいので、
//  拒否が出たときにどのシステムコールかがそのまま分かる形にした。

#import "LocalLink.h"
#import <sys/socket.h>
#import <netinet/in.h>
#import <netinet/tcp.h>
#import <arpa/inet.h>
#import <unistd.h>
#import <fcntl.h>
#import <errno.h>
#import <math.h>
#import <string.h>
#import <os/log.h>
#import <os/lock.h>
#import <stdatomic.h>
#import <notify.h>
#import <time.h>

static os_log_t MDPLinkLog(void) {
    static os_log_t l;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ l = os_log_create("com.hreinsson.SoundMaXXer", "link"); });
    return l;
}

// ---- 線の形式 ----
//
// TCP はバイトの列で、4 バイト境界では切れてくれない。recv が返す n が 4 の倍数だと
// 決めつけて n/4 サンプルだけ取ると、余りの 1〜3 バイトが捨てられる。そこから先は
// 隣り合う 2 サンプルにまたがる 4 バイトを float として読むことになり、指数部が
// 任意の値になるので NaN・1e38・非正規化まで飛ぶ。1 回ずれたら復帰しない。
//
// そこで
//   1. 送受とも端数をバイト単位で持ち越す（捨てない・送り直さない）
//   2. チャンクごとにマジックとサンプル数を付け、受け側で毎回検算する
// の両方を持たせた。1 だけだと、ずれたときに誰も気付けない。
//
// 同一機内の 127.0.0.1 しか通らないのでバイト順の変換はしない。送受ともこのファイル。
// 値は 'MDPL1001'。リトルエンディアンで書くので hexdump には "1001KLTE" と並ぶ。
#define MDP_LINK_MAGIC       0x45544c4b31303031ull
#define MDP_LINK_HDR_BYTES   12                      // マジック 8 + サンプル数 4
#define MDP_LINK_MAX_SAMPLES 4096                    // 1 チャンクの上限（2048 フレーム）
#define MDP_LINK_CHUNK_BYTES (MDP_LINK_HDR_BYTES + MDP_LINK_MAX_SAMPLES * sizeof(float))

// Audiomaxxer: the only thing that travels app -> extension. The app sends it when the user
// chooses "Play without Audiomaxxer"; the extension then ends its session.
static const char MDP_LINK_RELEASE[4] = {'A', 'M', 'X', 'R'};

// Audiomaxxer: the extension's status (LocalLink.h, MDPLinkState). Same 12-byte header as an
// audio chunk, with its own magic; `count` is the payload's size in bytes. A receiver that
// doesn't know it skips it byte by byte like any damaged chunk, so audio is never mistaken for it.
#define MDP_LINK_STATUS_MAGIC 0x5354534131303031ull
typedef struct {
    uint32_t state;
    uint32_t flags;
    uint32_t pid;
    uint32_t graceMs;
    uint64_t ioFrames;
} MDPLinkStatusWire;
_Static_assert(sizeof(MDPLinkStatusWire) == 24, "the status travels as 24 bytes");
#define MDP_LINK_STATUS_BYTES (MDP_LINK_HDR_BYTES + sizeof(MDPLinkStatusWire))
#define MDP_LINK_HEARTBEAT_NS (500ull * NSEC_PER_MSEC)

/// Same clock as ProcessInfo.systemUptime (mach_absolute_time), in ns.
static inline uint64_t MDPNowNs(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

// ---- 送り手 ----

#define SEND_RING_SAMPLES (48000 * 2 * 2)   // 2 秒

@implementation MDPLinkSender {
    int _fd;
    dispatch_queue_t _q;
    dispatch_source_t _timer;
    float *_ring;
    _Atomic uint64_t _w;
    uint64_t _r;
    BOOL _running;
    // 送信中のチャンク。_txOff はサンプルではなくバイト位置。
    uint8_t *_txBuf;
    size_t _txLen;
    size_t _txOff;
    uint32_t _txSamples;
    // Audiomaxxer: the status to report, packed so it is read whole:
    // state (bits 0-7) | flags (8-15) | graceMs (32-63). Written from any thread.
    _Atomic uint64_t _status;
    // Send the status at the next chance (it changed, or the connection is new).
    _Atomic int _statusDue;
    // When the last status went out (_q).
    uint64_t _lastStatusNs;
}

+ (MDPLinkSender *)shared {
    static MDPLinkSender *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[MDPLinkSender alloc] init]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _fd = -1;
        _q = dispatch_queue_create("com.hreinsson.SoundMaXXer.link.send", DISPATCH_QUEUE_SERIAL);
        _ring = calloc(SEND_RING_SAMPLES, sizeof(float));
        // malloc 由来なので先頭は 16 バイト境界。ヘッダ 12 の直後の float 配列も 4 で揃う。
        _txBuf = calloc(1, MDP_LINK_CHUNK_BYTES);
    }
    return self;
}

- (BOOL)connected { return _fd >= 0; }

- (void)start {
    if (_running) return;
    _running = YES;
    // Audiomaxxer: on _q, after a -stop's close that may still be queued (a process chosen again
    // while it ends starts the sender again right after stopping it). The timer's first pump
    // is queued after this.
    dispatch_async(_q, ^{
        self->_r = atomic_load(&self->_w);
        self->_txLen = self->_txOff = 0;
        self->_txSamples = 0;
        // 毎回 0 から数える。累計のままだと、今回何も送っていなくても
        // 「送信=188万」のように見えて、ログで判断を誤る。
        self->_sentFrames = 0;
    });
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _q);
    // 10ms ごとに溜まったぶんを送る。接続が無ければ張り直す。
    dispatch_source_set_timer(_timer, DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC, 2 * NSEC_PER_MSEC);
    __weak typeof(self) weak = self;
    dispatch_source_set_event_handler(_timer, ^{ [weak pump]; });
    dispatch_resume(_timer);
    os_log_error(MDPLinkLog(), "ET sender 開始");
}

- (void)stop {
    _running = NO;
    if (_timer) { dispatch_source_cancel(_timer); _timer = nil; }
    dispatch_async(_q, ^{
        // Audiomaxxer: a state the app hasn't heard yet is worth a connection (the extension
        // quits right after setting it, maybe before the link was ever up). Connecting to
        // 127.0.0.1 succeeds or is refused at once.
        if (self->_fd < 0 && atomic_load_explicit(&self->_statusDue, memory_order_acquire)) {
            [self ensureConnected];
        }
        if (self->_fd >= 0) {
            // Audiomaxxer: tell the app the latest state (Deactivated, with the grace) before
            // closing, if it can go at once. The chunk in flight goes first, so the status starts
            // on a header boundary; if even that can't finish, the close alone has to do.
            if ([self flushPending] && self->_fd >= 0) {
                atomic_store_explicit(&self->_statusDue, 1, memory_order_release);
                [self sendStatusIfDue];
            }
            if (self->_fd >= 0) { close(self->_fd); self->_fd = -1; }
        }
        self->_txLen = self->_txOff = 0;
        self->_txSamples = 0;
    });
    os_log(MDPLinkLog(), "sender 停止 sent=%llu", (unsigned long long)_sentFrames);
}

- (void)setState:(MDPLinkState)state flags:(uint32_t)flags graceMs:(uint32_t)graceMs {
    uint64_t packed = ((uint64_t)state & 0xff) | (((uint64_t)flags & 0xff) << 8)
                    | ((uint64_t)graceMs << 32);
    atomic_store_explicit(&_status, packed, memory_order_release);
    atomic_store_explicit(&_statusDue, 1, memory_order_release);
    os_log_error(MDPLinkLog(), "state %u flags=%u grace=%u", (unsigned)state, flags, graceMs);
}

/// Audiomaxxer: puts the status into _txBuf and sends it, when it changed or the heartbeat is
/// due. Only call with no chunk in flight (after -flushPending returned YES). NO if it stopped
/// part way (the rest goes out with the next -flushPending, like an audio chunk).
- (BOOL)sendStatusIfDue {
    uint64_t now = MDPNowNs();
    int due = atomic_exchange_explicit(&_statusDue, 0, memory_order_acq_rel);
    if (!due && now - _lastStatusNs < MDP_LINK_HEARTBEAT_NS) return YES;
    uint64_t packed = atomic_load_explicit(&_status, memory_order_acquire);
    uint64_t (^io)(void) = _ioFrames;
    MDPLinkStatusWire s = {
        .state = (uint32_t)(packed & 0xff),
        .flags = (uint32_t)((packed >> 8) & 0xff),
        .pid = (uint32_t)getpid(),
        .graceMs = (uint32_t)(packed >> 32),
        .ioFrames = io ? io() : 0,
    };
    uint64_t magic = MDP_LINK_STATUS_MAGIC;
    uint32_t count = (uint32_t)sizeof(s);
    memcpy(_txBuf, &magic, sizeof(magic));
    memcpy(_txBuf + 8, &count, sizeof(count));
    memcpy(_txBuf + MDP_LINK_HDR_BYTES, &s, sizeof(s));
    _txLen = MDP_LINK_STATUS_BYTES;
    _txOff = 0;
    _txSamples = 0;
    _lastStatusNs = now;
    return [self flushPending];
}

- (void)pushInterleaved:(const float *)samples frames:(uint32_t)frames channels:(uint32_t)channels {
    if (!samples || frames == 0) return;
    uint64_t w = atomic_load_explicit(&_w, memory_order_relaxed);
    for (uint32_t i = 0; i < frames; i++) {
        float l = samples[i * channels];
        float r = (channels > 1) ? samples[i * channels + 1] : l;
        _ring[(w + 0) % SEND_RING_SAMPLES] = l;
        _ring[(w + 1) % SEND_RING_SAMPLES] = r;
        w += 2;
    }
    atomic_store_explicit(&_w, w, memory_order_release);
}

- (void)ensureConnected {
    if (_fd >= 0) return;
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        os_log_error(MDPLinkLog(), "socket 失敗 errno=%d", errno);
        return;
    }
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    // Writing to a closed peer must fail with EPIPE, not kill the process with SIGPIPE.
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));

    struct sockaddr_in a;
    memset(&a, 0, sizeof(a));
    a.sin_family = AF_INET;
    a.sin_port = htons(MDP_LINK_PORT);
    inet_pton(AF_INET, MDP_LINK_HOST, &a.sin_addr);

    if (connect(fd, (struct sockaddr *)&a, sizeof(a)) != 0) {
        static int logged = 0;
        if (logged++ < 5) os_log_error(MDPLinkLog(), "MDP connect 失敗 errno=%d", errno);
        close(fd);
        return;
    }
    int fl = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, fl | O_NONBLOCK);
    _fd = fd;
    _r = atomic_load(&_w);   // 繋がった時点から送る
    // 前の接続で送り残したチャンクの途中から流すと、新しいストリームの先頭が
    // ヘッダにならない。持ち越しはここで捨てる。
    _txLen = _txOff = 0;
    _txSamples = 0;
    // Audiomaxxer: a new connection (maybe a new app process) learns the state first.
    atomic_store_explicit(&_statusDue, 1, memory_order_release);
    os_log_error(MDPLinkLog(), "MDP connect 成功 port=%d", MDP_LINK_PORT);
}

/// 送信中のチャンクの残りを吐き出す。全部出せたら YES。
/// 端数で止まったら _txOff にバイト位置を残して NO を返す。
/// send が返すのはバイト数で、float の途中で止まりうる。ここをサンプル単位で
/// 数えると端数バイトは送信済みなのに読み位置が戻り、同じサンプルの先頭を
/// 送り直す＝受け側が 1〜3 バイトずれる。だからバイトで数える。
- (BOOL)flushPending {
    while (_txOff < _txLen) {
        ssize_t sent = send(_fd, _txBuf + _txOff, _txLen - _txOff, 0);
        if (sent > 0) { _txOff += (size_t)sent; continue; }
        if (sent < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) return NO;
        os_log_error(MDPLinkLog(), "send 失敗 errno=%d", errno);
        close(_fd); _fd = -1;
        _txLen = _txOff = 0;
        _txSamples = 0;
        return NO;
    }
    // 送り切ったチャンクだけ数える。途中で止まったぶんは次の pump で数える。
    if (_txSamples) { _sentFrames += _txSamples / 2; _txSamples = 0; }
    return YES;
}

/// Audiomaxxer: reads what the app sent back (only MDP_LINK_RELEASE). NO if the app closed.
- (BOOL)readControl {
    char buf[64];
    ssize_t n = recv(_fd, buf, sizeof(buf), 0);
    if (n == 0 || (n < 0 && errno != EAGAIN && errno != EWOULDBLOCK)) {
        os_log_error(MDPLinkLog(), "app closed the link (n=%zd errno=%d)", n, errno);
        close(_fd); _fd = -1;
        _txLen = _txOff = 0;
        _txSamples = 0;
        return NO;
    }
    if (n >= (ssize_t)sizeof(MDP_LINK_RELEASE)) {
        for (ssize_t i = 0; i + (ssize_t)sizeof(MDP_LINK_RELEASE) <= n; i++) {
            if (memcmp(buf + i, MDP_LINK_RELEASE, sizeof(MDP_LINK_RELEASE)) == 0) {
                os_log_error(MDPLinkLog(), "release requested by the app");
                notify_post("com.hreinsson.soundmaxxer.dbg.relrecv");
                void (^cb)(void) = self.onRelease;
                if (cb) dispatch_async(dispatch_get_main_queue(), cb);
                break;
            }
        }
    }
    return YES;
}

- (void)pump {
    if (!_running) return;
    [self ensureConnected];
    if (_fd < 0) return;
    if (![self readControl]) return;

    if (![self flushPending]) return;   // 前回の残りが先
    if (![self sendStatusIfDue]) return;   // Audiomaxxer: the state, between two chunks

    uint64_t w = atomic_load_explicit(&_w, memory_order_acquire);
    uint64_t r = _r;
    if (w <= r) return;
    uint64_t avail = w - r;
    if (avail > SEND_RING_SAMPLES) { r = w - SEND_RING_SAMPLES; avail = SEND_RING_SAMPLES; }

    while (avail >= 2) {
        uint32_t n = (uint32_t)MIN(avail, (uint64_t)MDP_LINK_MAX_SAMPLES);
        n &= ~1u;   // 必ず偶数サンプルで切る。奇数だと以後 L と R が入れ替わる
        if (n == 0) break;

        uint64_t magic = MDP_LINK_MAGIC;
        uint32_t count = n;
        memcpy(_txBuf, &magic, sizeof(magic));
        memcpy(_txBuf + 8, &count, sizeof(count));
        float *payload = (float *)(void *)(_txBuf + MDP_LINK_HDR_BYTES);
        for (uint32_t i = 0; i < n; i++) payload[i] = _ring[(r + i) % SEND_RING_SAMPLES];

        _txLen = MDP_LINK_HDR_BYTES + (size_t)n * sizeof(float);
        _txOff = 0;
        _txSamples = n;

        // リングから _txBuf へ写した時点で読み位置を進める。送信が途中で止まっても
        // 残りは _txBuf が持っているので、リングを読み直す必要は無い。
        r += n;
        avail -= n;
        _r = r;

        if (![self flushPending]) return;   // 続きは次の pump
    }
    _r = r;
}

@end

// ---- 受け手 ----

#define RECV_RING_SAMPLES (48000 * 2 * 2)
#define RX_BUF_BYTES      65536     // 1 チャンク（最大 16396 バイト）より十分大きく取る

// Audiomaxxer: keeping the listening socket alive.
//
// When iOS suspends the app (its audio stopped: an interruption, an engine that didn't come
// back…) it makes the app's sockets "defunct". A defunct listening socket answers the
// extension's connect with RST (errno 61, over and over) but gives no sign here: a non-blocking
// accept on it returns EWOULDBLOCK, as if nobody had called (XNU checks the queue before
// so_error; EffectDeck's LocalLink.m found the same). Before this the app then never heard from
// the extension again: Audiomaxxer could be chosen but stayed silent until the app was
// restarted. A defunct socket leaves EBADF in SO_ERROR, so it is checked: every second while
// nobody is connected, when the connection ends (iOS breaks both at once) and when the app
// comes back to the foreground (-checkListener). A broken one is closed and opened again.
#define RX_PROBE_NS     (1ull * NSEC_PER_SEC)
// Retry opening it this often while that fails.
#define RX_RELISTEN_NS  (1ull * NSEC_PER_SEC)
// Events kept for the app between two -drainEvents: (it drains them 10 times a second).
#define RX_EVENTS       64

@implementation MDPLinkReceiver {
    int _listenFd;
    int _peerFd;
    dispatch_queue_t _q;
    dispatch_source_t _timer;
    float *_ring;
    _Atomic uint64_t _w;
    uint64_t _r;
    // 受信したバイトをそのまま溜める。float に切り出すのは境界が揃ってから。
    uint8_t *_rxBuf;
    size_t _rxLen;
    uint64_t _badSamples;
    // Audiomaxxer: the listening socket's health (all on _q).
    BOOL _wantListening;
    uint64_t _lastProbeNs;
    uint64_t _nextListenNs;
    uint64_t _listenBuiltNs;
    uint32_t _relistenDelayS;
    // Audiomaxxer: what happened, for the app (under _evLock).
    os_unfair_lock _evLock;
    MDPLinkEvent _events[RX_EVENTS];
    uint32_t _evStart;
    uint32_t _evCount;
}

+ (MDPLinkReceiver *)shared {
    static MDPLinkReceiver *s;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ s = [[MDPLinkReceiver alloc] init]; });
    return s;
}

- (instancetype)init {
    if ((self = [super init])) {
        _listenFd = -1;
        _peerFd = -1;
        _q = dispatch_queue_create("com.hreinsson.SoundMaXXer.link.recv", DISPATCH_QUEUE_SERIAL);
        _ring = calloc(RECV_RING_SAMPLES, sizeof(float));
        _rxBuf = calloc(1, RX_BUF_BYTES);
        _evLock = OS_UNFAIR_LOCK_INIT;
    }
    return self;
}

- (BOOL)listening { return _listenFd >= 0; }
- (BOOL)hasPeer   { return _peerFd >= 0; }

+ (uint32_t)targetFrames { return 2048; }

- (uint32_t)bufferedFrames {
    uint64_t w = atomic_load_explicit(&_w, memory_order_acquire);
    uint64_t r = _r;
    if (w <= r) return 0;
    uint64_t samples = w - r;
    if (samples > RECV_RING_SAMPLES) samples = RECV_RING_SAMPLES;
    return (uint32_t)(samples / 2);
}

// Audiomaxxer: everything that touches the sockets runs on _q (start and the app's calls hop
// onto it), so the listening socket can be rebuilt there without racing the main thread.
- (BOOL)start {
    __block BOOL ok = NO;
    dispatch_sync(_q, ^{
        self->_wantListening = YES;
        ok = [self openListener];
        if (!self->_timer) {
            self->_timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_q);
            dispatch_source_set_timer(self->_timer, DISPATCH_TIME_NOW, 5 * NSEC_PER_MSEC, 1 * NSEC_PER_MSEC);
            __weak typeof(self) weak = self;
            dispatch_source_set_event_handler(self->_timer, ^{ [weak pump]; });
            dispatch_resume(self->_timer);
        }
    });
    return ok;
}

- (void)stop {
    dispatch_async(_q, ^{
        self->_wantListening = NO;
        if (self->_timer) { dispatch_source_cancel(self->_timer); self->_timer = nil; }
        if (self->_peerFd >= 0) { close(self->_peerFd); self->_peerFd = -1; }
        if (self->_listenFd >= 0) { close(self->_listenFd); self->_listenFd = -1; }
        self->_rxLen = 0;
    });
}

/// Opens the listening socket if it isn't open. _q only.
- (BOOL)openListener {
    if (_listenFd >= 0) return YES;
    uint64_t now = MDPNowNs();
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) {
        os_log_error(MDPLinkLog(), "receiver socket 失敗 errno=%d", errno);
        _nextListenNs = now + RX_RELISTEN_NS;
        return NO;
    }
    int one = 1;
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof(one));

    struct sockaddr_in a;
    memset(&a, 0, sizeof(a));
    a.sin_family = AF_INET;
    a.sin_port = htons(MDP_LINK_PORT);
    inet_pton(AF_INET, MDP_LINK_HOST, &a.sin_addr);

    if (bind(fd, (struct sockaddr *)&a, sizeof(a)) != 0) {
        os_log_error(MDPLinkLog(), "bind 失敗 errno=%d", errno);
        close(fd);
        _nextListenNs = now + RX_RELISTEN_NS;
        return NO;
    }
    if (listen(fd, 1) != 0) {
        os_log_error(MDPLinkLog(), "listen 失敗 errno=%d", errno);
        close(fd);
        _nextListenNs = now + RX_RELISTEN_NS;
        return NO;
    }
    int fl = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, fl | O_NONBLOCK);
    _listenFd = fd;
    _rxLen = 0;
    _lastProbeNs = now;
    _listenBuiltNs = now;
    os_log_error(MDPLinkLog(), "MDP receiver 待ち受け開始 port=%d", MDP_LINK_PORT);
    return YES;
}

/// Is the listening socket still usable? A defunct one keeps EBADF in SO_ERROR (see the note
/// at RX_PROBE_NS); getsockopt failing counts as broken too. _q only.
- (void)probeListener {
    _lastProbeNs = MDPNowNs();
    if (_listenFd < 0) return;
    int e = 0;
    socklen_t l = sizeof(e);
    if (getsockopt(_listenFd, SOL_SOCKET, SO_ERROR, &e, &l) != 0) e = errno ? errno : EBADF;
    if (e != 0) [self abandonListener:e];
}

/// Closes a broken listening socket and opens a new one (pump retries if that fails). One that
/// lasted is replaced at once; one that breaks again within 10 s of being made (the same cause
/// each time) waits longer each time, 1, 2, 4 … 30 s, instead of being rebuilt every second
/// (EffectDeck's LocalLink.m does the same). _q only.
- (void)abandonListener:(int)err {
    uint64_t now = MDPNowNs();
    if (now - _listenBuiltNs < 10ull * NSEC_PER_SEC) {
        _relistenDelayS = _relistenDelayS == 0 ? 1 : MIN(_relistenDelayS * 2, 30u);
    } else {
        _relistenDelayS = 0;
    }
    os_log_error(MDPLinkLog(), "listening socket broken errno=%d, opening it again in %us",
                 err, _relistenDelayS);
    close(_listenFd);
    _listenFd = -1;
    BOOL ok = NO;
    if (_relistenDelayS == 0) ok = [self openListener];
    else _nextListenNs = now + (uint64_t)_relistenDelayS * NSEC_PER_SEC;
    MDPLinkEvent ev = { .kind = MDPLinkEventListenerRebuilt, .state = ok ? 1 : 0, .error = err };
    [self pushEvent:ev];
}

- (void)checkListener {
    dispatch_async(_q, ^{
        if (self->_peerFd < 0) [self probeListener];
    });
}

/// Ends the extension's connection. _q only.
- (void)closePeer:(int)err {
    if (_peerFd < 0) return;
    close(_peerFd);
    _peerFd = -1;
    _rxLen = 0;
    MDPLinkEvent ev = { .kind = MDPLinkEventDisconnected, .error = err };
    [self pushEvent:ev];
    // iOS breaks the connection and the listening socket together when it suspends the app.
    [self probeListener];
}

/// Keeps an event for the app; the oldest goes when 64 are waiting. _q only.
- (void)pushEvent:(MDPLinkEvent)ev {
    ev.uptime = (double)MDPNowNs() / 1e9;
    os_unfair_lock_lock(&_evLock);
    if (_evCount == RX_EVENTS) {
        _evStart = (_evStart + 1) % RX_EVENTS;
        _evCount--;
    }
    _events[(_evStart + _evCount) % RX_EVENTS] = ev;
    _evCount++;
    os_unfair_lock_unlock(&_evLock);
}

- (NSInteger)drainEvents:(MDPLinkEvent *)out max:(NSInteger)max {
    os_unfair_lock_lock(&_evLock);
    NSInteger n = MIN(max, (NSInteger)_evCount);
    for (NSInteger i = 0; i < n; i++) out[i] = _events[(_evStart + (uint32_t)i) % RX_EVENTS];
    _evStart = (_evStart + (uint32_t)n) % RX_EVENTS;
    _evCount -= (uint32_t)n;
    os_unfair_lock_unlock(&_evLock);
    return n;
}

/// A status message from the extension. _q only.
- (void)gotStatus:(const MDPLinkStatusWire *)s {
    MDPLinkEvent ev = {
        .kind = MDPLinkEventStatus, .state = s->state, .flags = s->flags, .pid = s->pid,
        .graceMs = s->graceMs, .ioFrames = s->ioFrames,
    };
    [self pushEvent:ev];
}

- (BOOL)sendRelease {
    if (_peerFd < 0) return NO;
    dispatch_async(_q, ^{
        if (self->_peerFd < 0) return;
        ssize_t n = send(self->_peerFd, MDP_LINK_RELEASE, sizeof(MDP_LINK_RELEASE), 0);
        os_log_error(MDPLinkLog(), "release sent n=%zd errno=%d", n, n < 0 ? errno : 0);
    });
    return YES;
}

/// チャンク本体をリングへ写す。
- (void)writeSamples:(const uint8_t *)bytes count:(uint32_t)count {
    uint64_t w = atomic_load_explicit(&_w, memory_order_relaxed);
    uint64_t badBefore = _badSamples;
    for (uint32_t i = 0; i < count; i++) {
        float v;
        // _rxBuf の途中から読むので 4 バイト境界に乗っている保証が無い。memcpy で取る。
        memcpy(&v, bytes + (size_t)i * sizeof(float), sizeof(v));
        // NaN や inf を 1 つ通すと IIR の状態が戻らなくなり、以後ずっと無音か轟音になる。
        // ここで落として数を記録する（黙って埋めると原因が見えない）。
        if (!isfinite(v)) { v = 0.0f; _badSamples++; }
        _ring[(w + i) % RECV_RING_SAMPLES] = v;
    }
    atomic_store_explicit(&_w, w + count, memory_order_release);
    _receivedFrames += count / 2;

    // ここで出さないと、同期ずれを伴わない非有限値（送り手側で既に壊れている音）が
    // 黙って 0 に置き換わる。consume 側の bad= は同期ずれが起きたときしか通らない。
    if (_badSamples > badBefore) {
        static int logged = 0;
        if (logged++ < 20) {
            os_log_error(MDPLinkLog(), "ET 非有限値 %llu 個を 0 にした 累計=%llu",
                         (unsigned long long)(_badSamples - badBefore),
                         (unsigned long long)_badSamples);
        }
    }
}

/// 溜めたバイト列から取り出せるチャンクを全部取り出し、残りを先頭へ寄せる。
/// ヘッダが揃わない端数・本体が届いていないチャンクはそのまま次の recv へ持ち越す。
- (void)consume {
    size_t off = 0;
    size_t skipped = 0;
    while (_rxLen - off >= MDP_LINK_HDR_BYTES) {
        uint64_t magic = 0;
        uint32_t count = 0;
        memcpy(&magic, _rxBuf + off, sizeof(magic));
        memcpy(&count, _rxBuf + off + 8, sizeof(count));
        // Audiomaxxer: the extension's status (LocalLink.h).
        if (magic == MDP_LINK_STATUS_MAGIC && count == sizeof(MDPLinkStatusWire)) {
            if (_rxLen - off < MDP_LINK_STATUS_BYTES) break;   // the rest is still coming
            MDPLinkStatusWire s;
            memcpy(&s, _rxBuf + off + MDP_LINK_HDR_BYTES, sizeof(s));
            [self gotStatus:&s];
            off += MDP_LINK_STATUS_BYTES;
            continue;
        }
        // 送り側が必ず偶数サンプルで切るので、奇数はずれている証拠として弾く。
        if (magic != MDP_LINK_MAGIC || count == 0 || (count & 1u) || count > MDP_LINK_MAX_SAMPLES) {
            off += 1;       // 1 バイトずつずらして次のマジックを探す
            skipped++;
            continue;
        }
        size_t need = MDP_LINK_HDR_BYTES + (size_t)count * sizeof(float);
        if (_rxLen - off < need) break;     // 本体がまだ揃っていない
        [self writeSamples:_rxBuf + off + MDP_LINK_HDR_BYTES count:count];
        off += need;
    }
    if (off > 0) {
        memmove(_rxBuf, _rxBuf + off, _rxLen - off);
        _rxLen -= off;
    }
    if (skipped > 0) {
        static int logged = 0;
        if (logged++ < 20) {
            os_log_error(MDPLinkLog(), "ET 同期ずれ %zu バイト読み飛ばし bad=%llu",
                         skipped, (unsigned long long)_badSamples);
        }
    }
}

- (void)pump {
    uint64_t now = MDPNowNs();
    // Audiomaxxer: a listening socket that couldn't be opened again is retried here.
    if (_listenFd < 0 && _wantListening && now >= _nextListenNs && [self openListener]) {
        MDPLinkEvent ev = { .kind = MDPLinkEventListenerRebuilt, .state = 1 };
        [self pushEvent:ev];
    }
    if (_peerFd < 0) {
        if (_listenFd < 0) return;
        // Audiomaxxer: nobody connected: is the listening socket still alive? (RX_PROBE_NS)
        if (now - _lastProbeNs >= RX_PROBE_NS) {
            [self probeListener];
            if (_listenFd < 0) return;
        }
        int c = accept(_listenFd, NULL, NULL);
        if (c >= 0) {
            // sendRelease writes to the extension, which may already be gone: EPIPE, not SIGPIPE.
            int one = 1;
            setsockopt(c, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof(one));
            int fl = fcntl(c, F_GETFL, 0);
            fcntl(c, F_SETFL, fl | O_NONBLOCK);
            _peerFd = c;
            _rxLen = 0;     // 前の相手の書きかけを新しいストリームに混ぜない
            os_log_error(MDPLinkLog(), "ET 接続を受けた");
            MDPLinkEvent ev = { .kind = MDPLinkEventConnected };
            [self pushEvent:ev];
        } else {
            // Audiomaxxer: an error other than "nobody is calling" (or a call that gave up, or
            // running out of descriptors, which a new socket wouldn't fix) means the listening
            // socket itself is broken.
            int e = errno;
            if (e != EAGAIN && e != EWOULDBLOCK && e != EINTR && e != ECONNABORTED
                && e != EMFILE && e != ENFILE && e != ENOBUFS && e != ENOMEM) {
                [self abandonListener:e];
            }
        }
        return;
    }
    for (int pass = 0; pass < 8; pass++) {
        // consume の後は必ず 1 チャンク未満しか残らないので空きはあるが、
        // 長さ 0 の recv は戻り値 0（＝切断）と区別できないので念のため止める。
        if (_rxLen >= RX_BUF_BYTES) return;
        ssize_t n = recv(_peerFd, _rxBuf + _rxLen, RX_BUF_BYTES - _rxLen, 0);
        if (n == 0) {
            os_log(MDPLinkLog(), "相手が切断した");
            [self closePeer:0];
            return;
        }
        if (n < 0) {
            if (errno == EAGAIN || errno == EWOULDBLOCK || errno == EINTR) return;
            int e = errno;
            os_log_error(MDPLinkLog(), "recv 失敗 errno=%d", e);
            [self closePeer:e];
            return;
        }
        // n は 4 の倍数とは限らない。端数は _rxBuf に残したまま次の recv と繋ぐ。
        _rxLen += (size_t)n;
        [self consume];
    }
}

- (uint32_t)readInterleaved:(float *)out frames:(uint32_t)frames {
    // Audiomaxxer: no re-anchoring here. The engine (DSPCore) decides when to start
    // reading (it primes to its own target) and trims with -discardFrames:.
    // Only a ring overflow (reader more than the whole ring behind) jumps forward.
    uint64_t w = atomic_load_explicit(&_w, memory_order_acquire);
    uint64_t r = _r;
    uint32_t want = frames * 2;
    if (w > r + RECV_RING_SAMPLES) {
        uint64_t behind = (uint64_t)[MDPLinkReceiver targetFrames] * 2ull;
        r = (w > behind) ? (w - behind) : 0;
    }
    uint64_t avail = (w > r) ? (w - r) : 0;
    uint32_t got = (uint32_t)MIN(avail, (uint64_t)want);
    for (uint32_t i = 0; i < got; i++) out[i] = _ring[(r + i) % RECV_RING_SAMPLES];
    for (uint32_t i = got; i < want; i++) out[i] = 0.0f;
    _r = r + got;
    return got / 2;
}

- (void)discardFrames:(uint32_t)frames {
    uint64_t w = atomic_load_explicit(&_w, memory_order_acquire);
    uint64_t r = _r + (uint64_t)frames * 2ull;
    _r = (r > w) ? w : r;
}

@end

// ---- Audiomaxxer: C entry points for the render thread (see DSPCore amx_set_source) ----

uint32_t MDPLinkPull(void *ctx, float *interleaved, uint32_t frames) {
    (void)ctx;
    if (!interleaved) return 0;
    return [MDPLinkReceiver.shared readInterleaved:interleaved frames:frames];
}

uint32_t MDPLinkAvailable(void *ctx) {
    (void)ctx;
    return MDPLinkReceiver.shared.bufferedFrames;
}

void MDPLinkDiscard(void *ctx, uint32_t frames) {
    (void)ctx;
    [MDPLinkReceiver.shared discardFrames:frames];
}
