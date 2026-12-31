#import "../../vendor/ui/ios/BloodViewController.h"

NS_ASSUME_NONNULL_BEGIN

/// Main iOS view controller hosting Plasma's Blood Metal surface, Matrix background worker thread,
/// iOS dark/light trait synchronization, memory-pressure eviction, and native photo/file pickers.
@interface PlasmaViewController : BloodViewController
- (void)presentAttachmentPickerForRoomId:(NSString *)roomId;
@end

NS_ASSUME_NONNULL_END
