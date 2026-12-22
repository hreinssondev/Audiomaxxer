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

/// Audiomaxxer: the app also listens here while it runs, and takes nothing from it. The extension
/// offers Audiomaxxer to iOS only while something answers (MDPAppIsRunning). Not the link port:
/// the app takes any connection there for the extension and shows it as connected.
#define MDP_PRESENCE_PORT 47232

/// Audiomaxxer: NO only when nothing listens on MDP_PRESENCE_PORT, i.e. the app isn't running.
/// Anything else (a sandbox refusal, a timeout) counts as running, so Audiomaxxer stays offered.
/// Blocks for at most 150 ms.
BOOL MDPAppIsRunning(void);

/// 送り手（拡張側）。接続は自動で張り直す。
@interface MDPLinkSender : NSObject
@property (class, readonly) MDPLinkSender *shared;
@property (nonatomic, readonly) BOOL connected;
@property (nonatomic, readonly) uint64_t sentFrames;
/// Audiomaxxer: the app asked to stop being the output (MDP_LINK_RELEASE came back on the
/// socket). Called on the main queue.
@property (nonatomic, copy, nullable) void (^onRelease)(void);
/// Audiomaxxer: called once (on the main queue) when the app can't be reached for a second:
/// it closed the link and nothing is listening any more (force quit, crash). Re-armed by -start.
@property (atomic, copy, nullable) void (^onAppGone)(void);
- (void)start;
- (void)stop;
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
/// Opens the listening socket if it isn't open. Not from the receiver's own callbacks' queue.
- (BOOL)start;
- (void)stop;
/// Audiomaxxer: checks the listening sockets now and opens them again if iOS broke them while the
/// app was suspended (also done every second while the extension isn't connected). Any thread.
- (void)checkListener;
/// Audiomaxxer: the listening socket was broken (errno; 0 when it is the retry that worked) and
/// was opened again, or not yet (it keeps trying). Called on the main queue; set it before -start.
@property (nonatomic, copy, nullable) void (^onListenerRepair)(int err, BOOL reopened);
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
