//  Adapted for Audiomaxxer from ios27-media-device-passthrough by satomasahiro2005
//  (https://github.com/satomasahiro2005/ios27-media-device-passthrough, MIT-0).
//  The original Japanese notes are kept: they record what was verified on device.

//  LocalLink.h
//  拡張 → プレイヤーアプリ へ PCM を運ぶローカル接続。
//
//  なぜこの形か（いずれも実機のサンドボックスログで確定）:
//    - App Group のファイル: deny file-write-data
//    - POSIX 共有メモリ:     deny ipc-posix-shm-read-data / ipc-posix-shm-write-create
//    - 待ち受け:             deny network-bind local:*:0
//  つまり拡張は「作る・待つ」が全部禁じられている。
//  一方、外へ繋ぐのは Media Device Extension の本来の用途（ネットワーク機器へ音を送る）
//  なので許されているはず。そこで待ち受けはプレイヤー側が持ち、拡張は繋ぎに行く。
//
//  形式: float32 インターリーブ 2ch 48kHz を、チャンクごとに 12 バイトのヘッダ
//  （マジック 8 + サンプル数 4）を付けて TCP で流す。中身はリトルエンディアンのまま。
//  ヘッダ無しの生 float を流していたが、TCP は 4 バイト境界では切れないので、
//  recv/send が返した端数バイトを捨てるか送り直すと以後の float が 2 サンプルに
//  またがって組み直され、NaN や 1e38 になる。しかも誰も気付けない。
//  端数はバイト単位で持ち越し、ヘッダで毎チャンク検算する。送受ともこのヘッダの実装。

#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

#define MDP_LINK_PORT 47231
#define MDP_LINK_HOST "127.0.0.1"

// ---- Audiomaxxer: the extension's state, sent to the app on the same connection ----
//
// The extension tells the app where it is in iOS's session: chosen (activated), delivering audio,
// released, deactivated. It connects as soon as it is chosen (not only once audio starts) and
// sends a status message whenever that changes, and every 0.5 s while connected with its count of
// system audio frames. So the app can show "Connecting…", tell a failed choice ("iOS dropped
// Audiomaxxer right after it was chosen") from a working one, and wait for the old extension
// process to end before the next try. Nothing depends on the heartbeat arriving: an extension
// that iOS suspends while nothing plays stays "connected".

/// Where the extension is. Values travel over the link: don't renumber.
typedef NS_ENUM(uint32_t, MDPLinkState) {
    MDPLinkStateNone        = 0,
    /// Chosen: the audio device is published, no audio delivered yet.
    MDPLinkStateActivated   = 1,
    /// startRealtimeSampleDelivery: system audio comes through.
    MDPLinkStateDelivering  = 2,
    /// stopRealtimeSampleDelivery: still chosen, nothing delivered.
    MDPLinkStateIdle        = 3,
    /// The app asked to stop being the output ("Play without Audiomaxxer").
    MDPLinkStateReleasing   = 4,
    /// No longer the output. The extension process ends `graceMs` later; choosing Audiomaxxer
    /// before then reaches this process, which can't be the output twice (MDPDriver.m).
    MDPLinkStateDeactivated = 5,
    /// The audio device could not be published.
    MDPLinkStateFailed      = 6,
};

/// Status flag: this activation reached a process that had already been the output (it was
/// waiting to end), so it can't work.
#define MDP_LINK_FLAG_STALE 1u

/// What the app's receiver saw, in order (see -drainEvents:max:).
typedef NS_ENUM(uint32_t, MDPLinkEventKind) {
    /// The extension connected.
    MDPLinkEventConnected       = 1,
    /// The extension's connection ended (`error`: errno, 0 when it closed normally).
    MDPLinkEventDisconnected    = 2,
    /// A status message (state, flags, pid, graceMs, ioFrames).
    MDPLinkEventStatus          = 3,
    /// The listening socket was broken (`error`) and has been opened again (`state` 1 when that
    /// worked, 0 when it is still being retried).
    MDPLinkEventListenerRebuilt = 4,
};

typedef struct {
    /// When it happened (seconds of system uptime, like ProcessInfo.systemUptime).
    double uptime;
    uint32_t kind;       // MDPLinkEventKind
    uint32_t state;      // MDPLinkState (status)
    uint32_t flags;      // MDP_LINK_FLAG_* (status)
    uint32_t pid;        // the extension's process (status)
    uint32_t graceMs;    // Deactivated: ms until the extension process ends (status)
    int32_t error;       // errno (Disconnected, ListenerRebuilt)
    uint64_t ioFrames;   // system audio frames the extension has received in total (status)
} MDPLinkEvent;

/// 送り手（拡張側）。接続は自動で張り直す。
@interface MDPLinkSender : NSObject
@property (class, readonly) MDPLinkSender *shared;
@property (nonatomic, readonly) BOOL connected;
@property (nonatomic, readonly) uint64_t sentFrames;
/// Audiomaxxer: the app asked to stop being the output (MDP_LINK_RELEASE came back on the
/// socket). Called on the main queue.
@property (nonatomic, copy, nullable) void (^onRelease)(void);
/// Audiomaxxer: total system audio frames received, for the status messages. Called on the
/// sender's queue; set it before -start.
@property (nonatomic, copy, nullable) uint64_t (^ioFrames)(void);
- (void)start;
/// Closes the connection. The latest state (-setState:…) is sent first if it can go at once.
- (void)stop;
/// Audiomaxxer: the state reported to the app. Sent at once (or on connecting), then every 0.5 s.
/// Any thread.
- (void)setState:(MDPLinkState)state flags:(uint32_t)flags graceMs:(uint32_t)graceMs;
/// リアルタイムスレッドから呼ぶ。内部のリングに積むだけで、送信は別スレッド。
- (void)pushInterleaved:(const float *)samples frames:(uint32_t)frames channels:(uint32_t)channels;
@end

/// 受け手（プレイヤー側）。
@interface MDPLinkReceiver : NSObject
@property (class, readonly) MDPLinkReceiver *shared;
@property (nonatomic, readonly) BOOL listening;
@property (nonatomic, readonly) BOOL hasPeer;
@property (nonatomic, readonly) uint64_t receivedFrames;
/// まだ読み出していないフレーム数。そのまま遅延になる。
@property (nonatomic, readonly) uint32_t bufferedFrames;

/// 再同期のときに置く、書き位置からの遅れ（フレーム）。
/// 設計上の定数なので、遅れの表示にはこちらを使う。
/// bufferedFrames はその瞬間の溜まりで、払うたびに動く。
@property (class, nonatomic, readonly) uint32_t targetFrames;
/// Opens the listening socket (if it isn't open) and starts serving it. Main thread.
/// NO if it can't be opened now; it keeps trying on its own.
- (BOOL)start;
- (void)stop;
/// Audiomaxxer: copies up to `max` events, oldest first, into `out` and forgets them. Returns
/// how many. Main thread. Up to 64 are kept; older ones are dropped.
- (NSInteger)drainEvents:(MDPLinkEvent *)out max:(NSInteger)max;
/// Audiomaxxer: checks the listening socket now and opens it again if iOS broke it while the app
/// was suspended (call when coming back to the foreground). Any thread.
- (void)checkListener;
/// 受信済みのサンプルを取り出す。足りない分は無音で埋める。
- (uint32_t)readInterleaved:(float *)out frames:(uint32_t)frames;
/// Drops up to `frames` buffered frames (used to trim latency after a stall).
- (void)discardFrames:(uint32_t)frames;
/// Audiomaxxer: asks the extension to end its session, so iOS goes back to the normal output.
/// NO when the extension isn't connected.
- (BOOL)sendRelease;
@end

/// Audiomaxxer: plain C wrappers for the render thread. Signatures match DSPCore's
/// amx_pull_fn / amx_avail_fn / amx_discard_fn. `ctx` is unused.
uint32_t MDPLinkPull(void *_Nullable ctx, float *_Nullable interleaved, uint32_t frames);
uint32_t MDPLinkAvailable(void *_Nullable ctx);
void MDPLinkDiscard(void *_Nullable ctx, uint32_t frames);

NS_ASSUME_NONNULL_END
