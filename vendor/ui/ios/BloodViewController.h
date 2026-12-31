#import <UIKit/UIKit.h>

/// One Blood window per controller. Link the app's generated BloodApp.h and
/// archive, this adapter, and mac/metal_mac.m. Main thread only unless noted.
@interface BloodViewController : UIViewController
@property(nonatomic, readonly) uint64_t bloodSessionHandle;
/// The underlying Metal view in logical point coordinates matching Blood's layout rects.
@property(nonatomic, readonly, nullable) UIView *bloodSurfaceView;
- (instancetype)initWithSnapshotURL:(NSURL *)url;
/// Thread-safe wakeup that schedules a main-thread Tick frame when background work finishes.
- (void)wakeDisplayLink;
/// Synchronously executes `block` on the dedicated 8 MB-stack Blood UI thread that owns the session.
- (void)runOnBloodThread:(dispatch_block_t)block;
/// Triggers an immediate Tick event on the main thread (e.g. after native UIKit input edits).
- (void)sendSyntheticTick;
/// Syncs the host controller background, keyboard appearance, and compact accessory bar with Plasma's dark/light theme.
- (void)applyChromeDark:(BOOL)isDark;
/// Called on the main thread right after `blood_ios_open` returns a non-zero handle.
- (void)bloodSessionDidOpen:(uint64_t)handle;
/// Called on the main thread right after each Blood frame finishes rendering.
- (void)bloodFrameDidPresent:(uint64_t)handle;
/// Called on the main thread right before `blood_ios_close` tears down `handle`.
- (void)bloodSessionWillClose:(uint64_t)handle;
/// Called when the app scene enters or leaves active foreground state.
- (void)bloodSceneForegroundChanged:(BOOL)foreground;
/// Called when the user taps Paste while the system pasteboard contains an image. Return YES if handled.
- (BOOL)bloodHandlePasteImage:(nonnull UIImage *)image;
/// Deterministically closes the Blood session, stops the worker thread, and releases Metal resources.
- (void)closeSession;
@end
