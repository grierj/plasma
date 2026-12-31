#import "PlasmaViewController.h"
#import "PlasmaIosHost.h"
#import "BloodApp.h"
#import <PhotosUI/PhotosUI.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

@interface PlasmaPickerToken : NSObject
@property(nonatomic, copy) NSString *roomId;
@property(nonatomic) uint64_t sessionGen;
@property(nonatomic) uint64_t requestId;
@end
@implementation PlasmaPickerToken
@end

@interface PlasmaViewController () <PHPickerViewControllerDelegate, UIDocumentPickerDelegate, UITextFieldDelegate>
@property(nonatomic, strong, nullable) NSThread *workerThread;
@property(nonatomic, strong, nullable) PlasmaPickerToken *activePickerToken;
@property(nonatomic) uint64_t pickerRequestSeq;
@property(nonatomic) uint64_t activeHandle;

// Native UIKit login fields overlaid directly on Plasma's Homeserver / Username / Password boxes
// so iOS Password AutoFill (1Password, Apple Passwords, Bitwarden) and native Paste work seamlessly.
@property(nonatomic, strong, nullable) UITextField *hsField;
@property(nonatomic, strong, nullable) UITextField *userField;
@property(nonatomic, strong, nullable) UITextField *passField;
@property(nonatomic) BOOL loginFieldsSeeded;
@property(nonatomic) BOOL loginOverlayDark;
@property(nonatomic) BOOL plasmaIsDark;
@property(nonatomic) BOOL keyboardVisible;
@property(nonatomic) BOOL notificationPermissionRequested;
@end

@implementation PlasmaViewController

- (UITextField *)makeLoginFieldWithPlaceholder:(NSString *)placeholder
                                   contentType:(UITextContentType)contentType
                                  keyboardType:(UIKeyboardType)keyboardType
                                 returnKeyType:(UIReturnKeyType)returnKeyType
                                        secure:(BOOL)secure
                                           tag:(NSInteger)tag {
    UITextField *tf = [[UITextField alloc] initWithFrame:CGRectZero];
    tf.tag = tag;
    tf.delegate = self;
    tf.placeholder = placeholder;
    tf.textContentType = contentType;
    tf.keyboardType = keyboardType;
    tf.returnKeyType = returnKeyType;
    tf.secureTextEntry = secure;
    tf.autocorrectionType = UITextAutocorrectionTypeNo;
    tf.autocapitalizationType = UITextAutocapitalizationTypeNone;
    tf.spellCheckingType = UITextSpellCheckingTypeNo;
    tf.smartQuotesType = UITextSmartQuotesTypeNo;
    tf.smartDashesType = UITextSmartDashesTypeNo;
    tf.clearButtonMode = UITextFieldViewModeWhileEditing;
    tf.font = [UIFont systemFontOfSize:13.5 weight:UIFontWeightRegular];
    tf.layer.cornerRadius = 8.0;
    tf.layer.borderWidth = 1.0;
    tf.clipsToBounds = YES;
    tf.hidden = YES;

    UIView *leftPad = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 12, 1)];
    tf.leftView = leftPad;
    tf.leftViewMode = UITextFieldViewModeAlways;
    UIView *rightPad = [[UIView alloc] initWithFrame:CGRectMake(0, 0, 8, 1)];
    tf.rightView = rightPad;
    tf.rightViewMode = UITextFieldViewModeUnlessEditing;

    [tf addTarget:self action:@selector(loginFieldChanged:) forControlEvents:UIControlEventEditingChanged];
    return tf;
}

- (void)applyLoginFieldThemeDark:(BOOL)isDark {
    _loginOverlayDark = isDark;
    UIColor *bg = isDark
        ? [UIColor colorWithRed:0.090 green:0.106 blue:0.145 alpha:1.0]
        : [UIColor colorWithRed:1.000 green:1.000 blue:1.000 alpha:1.0];
    UIColor *fg = isDark
        ? [UIColor colorWithRed:0.933 green:0.945 blue:0.973 alpha:1.0]
        : [UIColor colorWithRed:0.102 green:0.114 blue:0.149 alpha:1.0];
    UIColor *ph = isDark
        ? [UIColor colorWithRed:0.530 green:0.565 blue:0.655 alpha:1.0]
        : [UIColor colorWithRed:0.450 green:0.478 blue:0.545 alpha:1.0];
    UIColor *border = isDark
        ? [UIColor colorWithRed:0.200 green:0.227 blue:0.302 alpha:1.0]
        : [UIColor colorWithRed:0.835 green:0.816 blue:0.780 alpha:1.0];
    UIColor *accent = [UIColor colorWithRed:0.486 green:0.361 blue:1.000 alpha:1.0];

    NSArray<UITextField *> *fields = @[_hsField, _userField, _passField];
    NSArray<NSString *> *placeholders = @[@"https://matrix.org", @"@alice:matrix.org", @"Enter account password"];
    for (NSUInteger i = 0; i < fields.count; i++) {
        UITextField *tf = fields[i];
        tf.backgroundColor = bg;
        tf.textColor = fg;
        tf.tintColor = accent;
        tf.keyboardAppearance = isDark ? UIKeyboardAppearanceDark : UIKeyboardAppearanceLight;
        tf.layer.borderColor = tf.isFirstResponder ? accent.CGColor : border.CGColor;
        tf.attributedPlaceholder = [[NSAttributedString alloc]
            initWithString:placeholders[i]
                attributes:@{NSForegroundColorAttributeName: ph}];
    }
}

- (void)viewDidLoad {
    [super viewDidLoad];
    _plasmaIsDark = (self.traitCollection.userInterfaceStyle != UIUserInterfaceStyleLight);
    [self applyChromeDark:_plasmaIsDark];

    // Attach native UIKit login fields onto the Blood Metal surface so iOS AutoFill sees a
    // sibling Username + Password form in the same view hierarchy.
    UIView *host = self.bloodSurfaceView ?: self.view;
    _hsField = [self makeLoginFieldWithPlaceholder:@"https://matrix.org"
                                       contentType:UITextContentTypeURL
                                      keyboardType:UIKeyboardTypeURL
                                     returnKeyType:UIReturnKeyNext
                                            secure:NO
                                               tag:0];
    _userField = [self makeLoginFieldWithPlaceholder:@"@alice:matrix.org"
                                         contentType:UITextContentTypeUsername
                                        keyboardType:UIKeyboardTypeEmailAddress
                                       returnKeyType:UIReturnKeyNext
                                              secure:NO
                                                 tag:1];
    _passField = [self makeLoginFieldWithPlaceholder:@"Enter account password"
                                         contentType:UITextContentTypePassword
                                        keyboardType:UIKeyboardTypeDefault
                                       returnKeyType:UIReturnKeyGo
                                              secure:YES
                                                 tag:2];
    [host addSubview:_hsField];
    [host addSubview:_userField];
    [host addSubview:_passField];
    [self applyLoginFieldThemeDark:_plasmaIsDark];

    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(handleMemoryWarning:)
                                               name:UIApplicationDidReceiveMemoryWarningNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(handleKeyboardWillShow:)
                                               name:UIKeyboardWillShowNotification
                                             object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self
                                           selector:@selector(handleKeyboardWillHide:)
                                               name:UIKeyboardWillHideNotification
                                             object:nil];
    __weak PlasmaViewController *weakSelf = self;
    [self registerForTraitChanges:@[UITraitUserInterfaceStyle.class]
                      withHandler:^(__kindof id<UITraitEnvironment> _Nonnull env, UITraitCollection * _Nonnull prev) {
        (void)prev;
        PlasmaViewController *strongSelf = weakSelf;
        if (!strongSelf || !strongSelf.activeHandle) return;
        BOOL isDark = env.traitCollection.userInterfaceStyle != UIUserInterfaceStyleLight;
        uint64_t h = strongSelf.activeHandle;
        [strongSelf runOnBloodThread:^{
            plasma_ios_set_appearance(h, isDark ? 1u : 0u);
        }];
        [strongSelf wakeDisplayLink];
    }];
}

- (void)dealloc {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (_activeHandle) {
        PlasmaIosHostUnregisterController(_activeHandle);
    }
}

- (UIStatusBarStyle)preferredStatusBarStyle {
    return _plasmaIsDark
        ? UIStatusBarStyleLightContent
        : UIStatusBarStyleDarkContent;
}

- (void)syncSafeInsetsToBlood {
    if (!_activeHandle) return;
    UIEdgeInsets insets = self.view.safeAreaInsets;
    float top = (float)insets.top;
    float bottom = _keyboardVisible ? 0.0f : (float)insets.bottom;
    uint64_t h = _activeHandle;
    [self runOnBloodThread:^{
        plasma_ios_set_safe_insets(h, top, bottom);
    }];
    [self wakeDisplayLink];
}

- (void)viewSafeAreaInsetsDidChange {
    [super viewSafeAreaInsetsDidChange];
    [self syncSafeInsetsToBlood];
}

- (void)handleKeyboardWillShow:(NSNotification *)note {
    (void)note;
    if (!_keyboardVisible) {
        _keyboardVisible = YES;
        [self syncSafeInsetsToBlood];
    }
}

- (void)handleKeyboardWillHide:(NSNotification *)note {
    (void)note;
    if (_keyboardVisible) {
        _keyboardVisible = NO;
        [self syncSafeInsetsToBlood];
    }
}

- (void)bloodSessionDidOpen:(uint64_t)handle {
    _activeHandle = handle;
    _loginFieldsSeeded = NO;
    PlasmaIosHostRegisterController(handle, self);
    [self syncSafeInsetsToBlood];
    __block uint64_t workerHandle = 0;
    [self runOnBloodThread:^{
        workerHandle = plasma_ios_worker_handle(handle);
    }];
    if (workerHandle != 0uLL) {
        NSThread *thread = [[NSThread alloc] initWithTarget:self
                                                   selector:@selector(workerEntry:)
                                                     object:@(workerHandle)];
        thread.name = @"chat.plasma.matrix-worker";
        thread.stackSize = 4u * 1024u * 1024u;
        thread.qualityOfService = NSQualityOfServiceUserInitiated;
        _workerThread = thread;
        [thread start];
    }
}

- (void)bloodFrameDidPresent:(uint64_t)handle {
    if (!handle || !_hsField || !_userField || !_passField) return;
    __block plasma_ios_IosLoginOverlay ov = {0};
    __block uint32_t ok = 0;
    [self runOnBloodThread:^{
        ok = plasma_ios_login_overlay(handle, &ov);
    }];
    BOOL activeDark = (ov.is_dark != 0);
    if (activeDark != _plasmaIsDark) {
        _plasmaIsDark = activeDark;
        [self applyChromeDark:activeDark];
        [self setNeedsStatusBarAppearanceUpdate];
    }
    if (ok && ov.active) {
        if (!_loginFieldsSeeded) {
            _loginFieldsSeeded = YES;
            uint8_t buf[512] = {0};
            uint8_t *bufPtr = buf;
            size_t bufCap = sizeof(buf);
            __block uint64_t n = 0;
            [self runOnBloodThread:^{
                n = plasma_ios_get_login_homeserver(handle, bufPtr, bufCap);
            }];
            if (n > 0 && n <= bufCap) {
                NSString *hs = [[NSString alloc] initWithBytes:buf length:(NSUInteger)n encoding:NSUTF8StringEncoding];
                if (hs.length && !_hsField.isFirstResponder) {
                    _hsField.text = hs;
                }
            }
        }
        BOOL wantDark = (ov.is_dark != 0);
        if (wantDark != _loginOverlayDark) {
            [self applyLoginFieldThemeDark:wantDark];
        }
        BOOL wantSecure = (ov.pass_visible == 0);
        if (_passField.secureTextEntry != wantSecure) {
            NSString *existing = _passField.text;
            _passField.secureTextEntry = wantSecure;
            if (existing.length) _passField.text = existing;
        }
        BOOL enabled = (ov.login_busy == 0);
        _hsField.enabled = enabled;
        _userField.enabled = enabled;
        _passField.enabled = enabled;

        _hsField.frame = CGRectMake(ov.hs_x, ov.hs_y, ov.hs_w, ov.hs_h);
        _userField.frame = CGRectMake(ov.user_x, ov.user_y, ov.user_w, ov.user_h);
        _passField.frame = CGRectMake(ov.pass_x, ov.pass_y, ov.pass_w, ov.pass_h);
        _hsField.hidden = NO;
        _userField.hidden = NO;
        _passField.hidden = NO;
    } else if (!_hsField.hidden || !_userField.hidden || !_passField.hidden) {
        if (_hsField.isFirstResponder) [_hsField resignFirstResponder];
        if (_userField.isFirstResponder) [_userField resignFirstResponder];
        if (_passField.isFirstResponder) [_passField resignFirstResponder];
        _hsField.hidden = YES;
        _userField.hidden = YES;
        _passField.hidden = YES;
        _passField.text = @"";
        _loginFieldsSeeded = NO;
    }
}

- (void)syncSingleLoginField:(UITextField *)field {
    if (!_activeHandle || !field) return;
    NSString *val = field.text ?: @"";
    NSData *utf8 = [val dataUsingEncoding:NSUTF8StringEncoding];
    uint64_t h = _activeHandle;
    uint32_t which = (uint32_t)field.tag;
    [self runOnBloodThread:^{
        plasma_ios_set_login_field(h, which, utf8.bytes, utf8.length);
    }];
}

- (void)loginFieldChanged:(UITextField *)sender {
    [self syncSingleLoginField:sender];
}

- (void)textFieldDidBeginEditing:(UITextField *)textField {
    (void)textField;
    [self applyLoginFieldThemeDark:_loginOverlayDark];
}

- (void)textFieldDidEndEditing:(UITextField *)textField {
    [self syncSingleLoginField:textField];
    [self applyLoginFieldThemeDark:_loginOverlayDark];
}

- (BOOL)textFieldShouldReturn:(UITextField *)textField {
    [self syncSingleLoginField:textField];
    if (textField == _hsField) {
        [_userField becomeFirstResponder];
    } else if (textField == _userField) {
        [_passField becomeFirstResponder];
    } else if (textField == _passField) {
        [self syncSingleLoginField:_hsField];
        [self syncSingleLoginField:_userField];
        [self syncSingleLoginField:_passField];
        [_passField resignFirstResponder];
        uint64_t h = _activeHandle;
        if (h) {
            [self runOnBloodThread:^{
                plasma_ios_submit_login(h);
            }];
            [self sendSyntheticTick];
        }
    }
    return NO;
}

- (void)bloodSessionWillClose:(uint64_t)handle {
    PlasmaIosHostUnregisterController(handle);
    _activeHandle = 0uLL;
    _activePickerToken = nil;
    [self purgeStagedAttachments];
}

- (void)bloodSceneForegroundChanged:(BOOL)foreground {
    if (!_activeHandle) return;
    uint64_t h = _activeHandle;
    [self runOnBloodThread:^{
        plasma_ios_set_foreground(h, foreground ? 1u : 0u);
    }];
    if (foreground) {
        [self wakeDisplayLink];
    }
}

- (void)purgeStagedAttachments {
    NSURL *dir = [self attachmentStagingDirectory];
    NSArray<NSURL *> *files = [NSFileManager.defaultManager contentsOfDirectoryAtURL:dir includingPropertiesForKeys:nil options:0 error:nil];
    for (NSURL *url in files) {
        [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    }
}

- (BOOL)bloodHandlePasteImage:(UIImage *)image {
    if (!_activeHandle || !image) return NO;
    NSData *imgData = UIImagePNGRepresentation(image);
    NSString *ext = @"png";
    // Cap raw PNG at 16 MB; fall back to high-quality JPEG for very large camera photos.
    if (!imgData.length || imgData.length > 16u * 1024u * 1024u) {
        imgData = UIImageJPEGRepresentation(image, 0.88);
        ext = @"jpg";
    }
    if (!imgData.length || imgData.length > 24u * 1024u * 1024u) return NO;
    NSString *name = [NSString stringWithFormat:@"pasted-%@.%@", NSUUID.UUID.UUIDString, ext];
    NSURL *dest = [[self attachmentStagingDirectory] URLByAppendingPathComponent:name];
    if (![imgData writeToURL:dest atomically:YES]) return NO;
    NSData *pathData = [dest.path dataUsingEncoding:NSUTF8StringEncoding];
    if (!pathData.length) {
        [NSFileManager.defaultManager removeItemAtURL:dest error:nil];
        return NO;
    }
    uint64_t h = _activeHandle;
    __block uint32_t staged = 0u;
    [self runOnBloodThread:^{
        staged = plasma_ios_stage_pasted_file(h, pathData.bytes, pathData.length);
    }];
    if (staged) {
        [self sendSyntheticTick];
        return YES;
    }
    [NSFileManager.defaultManager removeItemAtURL:dest error:nil];
    return NO;
}

- (void)workerEntry:(NSNumber *)boxedHandle {
    @autoreleasepool {
        uint64_t workerHandle = boxedHandle.unsignedLongLongValue;
        blood_thread_enter();
        plasma_ios_run_worker(workerHandle);
        blood_thread_leave();
    }
}

- (void)handleMemoryWarning:(NSNotification *)note {
    (void)note;
    if (_activeHandle) {
        uint64_t h = _activeHandle;
        [self runOnBloodThread:^{
            plasma_ios_memory_warning(h);
        }];
        // Run an immediate synthetic tick so Metal texture releases execute inside an active send: frame!
        [self sendSyntheticTick];
    }
}

- (NSURL *)attachmentStagingDirectory {
    NSURL *caches = [[NSFileManager.defaultManager URLsForDirectory:NSCachesDirectory inDomains:NSUserDomainMask] firstObject];
    NSURL *dir = [caches URLByAppendingPathComponent:@"PlasmaAttachments" isDirectory:YES];
    [NSFileManager.defaultManager createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return dir;
}

- (void)deliverPickedFilePath:(NSString *)path forToken:(PlasmaPickerToken *)token {
    if (!_activeHandle || !token || !token.roomId.length || !path.length) {
        if (path.length) [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        return;
    }
    NSData *ridData = [token.roomId dataUsingEncoding:NSUTF8StringEncoding];
    NSData *pathData = [path dataUsingEncoding:NSUTF8StringEncoding];
    if (!ridData.length || !pathData.length) {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
        return;
    }
    uint64_t h = _activeHandle;
    uint64_t sgen = token.sessionGen;
    __block uint32_t accepted = 0u;
    [self runOnBloodThread:^{
        accepted = plasma_ios_file_picked_gen(h, sgen, ridData.bytes, ridData.length, pathData.bytes, pathData.length);
    }];
    if (accepted) {
        [self sendSyntheticTick];
    } else {
        [NSFileManager.defaultManager removeItemAtPath:path error:nil];
    }
}

- (void)presentAttachmentPickerForRoomId:(NSString *)roomId {
    if (self.presentedViewController || !_activeHandle) return;
    __block uint64_t curGen = 0uLL;
    uint64_t h = _activeHandle;
    [self runOnBloodThread:^{
        curGen = plasma_ios_session_gen(h);
    }];
    PlasmaPickerToken *token = [[PlasmaPickerToken alloc] init];
    token.roomId = roomId;
    token.sessionGen = curGen;
    token.requestId = ++_pickerRequestSeq;
    _activePickerToken = token;

    UIAlertController *sheet = [UIAlertController alertControllerWithTitle:@"Attach to Message"
                                                                   message:nil
                                                            preferredStyle:UIAlertControllerStyleActionSheet];
    __weak PlasmaViewController *weakSelf = self;
    [sheet addAction:[UIAlertAction actionWithTitle:@"Photo Library"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf presentPhotoPicker];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Browse Files"
                                              style:UIAlertActionStyleDefault
                                            handler:^(__unused UIAlertAction *action) {
        [weakSelf presentDocumentPicker];
    }]];
    [sheet addAction:[UIAlertAction actionWithTitle:@"Cancel"
                                              style:UIAlertActionStyleCancel
                                            handler:^(__unused UIAlertAction *action) {
        if (weakSelf.activePickerToken == token) weakSelf.activePickerToken = nil;
    }]];

    UIPopoverPresentationController *popover = sheet.popoverPresentationController;
    if (popover) {
        popover.sourceView = self.view;
        popover.sourceRect = CGRectMake(CGRectGetMidX(self.view.bounds), CGRectGetMaxY(self.view.bounds) - 64.0, 1.0, 1.0);
        popover.permittedArrowDirections = UIPopoverArrowDirectionDown;
    }
    [self presentViewController:sheet animated:YES completion:nil];
}

- (void)presentPhotoPicker {
    PHPickerConfiguration *config = [[PHPickerConfiguration alloc] init];
    config.selectionLimit = 1;
    config.filter = [PHPickerFilter anyFilterMatchingSubfilters:@[PHPickerFilter.imagesFilter, PHPickerFilter.videosFilter]];
    PHPickerViewController *picker = [[PHPickerViewController alloc] initWithConfiguration:config];
    picker.delegate = self;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)presentDocumentPicker {
    UIDocumentPickerViewController *picker = [[UIDocumentPickerViewController alloc]
        initForOpeningContentTypes:@[UTTypeItem]
                            asCopy:YES];
    picker.delegate = self;
    picker.allowsMultipleSelection = NO;
    [self presentViewController:picker animated:YES completion:nil];
}

- (void)picker:(PHPickerViewController *)picker didFinishPicking:(NSArray<PHPickerResult *> *)results {
    PlasmaPickerToken *token = _activePickerToken;
    _activePickerToken = nil;
    [picker dismissViewControllerAnimated:YES completion:nil];
    PHPickerResult *first = results.firstObject;
    if (!first || !token) return;
    NSItemProvider *provider = first.itemProvider;
    NSString *typeId = provider.registeredTypeIdentifiers.firstObject ?: UTTypeImage.identifier;
    __weak PlasmaViewController *weakSelf = self;
    [provider loadFileRepresentationForTypeIdentifier:typeId completionHandler:^(NSURL * _Nullable url, NSError * _Nullable error) {
        if (error || !url) return;
        NSString *ext = url.pathExtension.length ? url.pathExtension : @"bin";
        NSString *name = [NSString stringWithFormat:@"photo-%@.%@", NSUUID.UUID.UUIDString, ext];
        NSURL *dest = [[weakSelf attachmentStagingDirectory] URLByAppendingPathComponent:name];
        NSError *copyErr = nil;
        [NSFileManager.defaultManager copyItemAtURL:url toURL:dest error:&copyErr];
        dispatch_async(dispatch_get_main_queue(), ^{
            if (!copyErr) {
                [weakSelf deliverPickedFilePath:dest.path forToken:token];
            }
        });
    }];
}

- (void)documentPicker:(UIDocumentPickerViewController *)controller didPickDocumentsAtURLs:(NSArray<NSURL *> *)urls {
    (void)controller;
    PlasmaPickerToken *token = _activePickerToken;
    _activePickerToken = nil;
    NSURL *src = urls.firstObject;
    if (!src || !token) return;
    NSString *filename = src.lastPathComponent.length ? src.lastPathComponent : @"attachment";
    NSURL *dest = [[self attachmentStagingDirectory] URLByAppendingPathComponent:
        [NSString stringWithFormat:@"%@-%@", NSUUID.UUID.UUIDString, filename]];
    NSError *err = nil;
    [NSFileManager.defaultManager copyItemAtURL:src toURL:dest error:&err];
    if (!err) {
        [self deliverPickedFilePath:dest.path forToken:token];
    }
}

- (void)documentPickerWasCancelled:(UIDocumentPickerViewController *)controller {
    (void)controller;
    _activePickerToken = nil;
}

@end
