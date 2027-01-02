#import "PlasmaIosHost.h"
#import "PlasmaViewController.h"
#import <Security/Security.h>
#import <UserNotifications/UserNotifications.h>
#import <MediaPlayer/MediaPlayer.h>
#import <os/lock.h>

static NSString * const kPlasmaKeychainService = @"chat.plasma.ios.master-key";

static os_unfair_lock gRegistryLock = OS_UNFAIR_LOCK_INIT;
static NSMapTable<NSNumber *, PlasmaViewController *> *gControllers = nil;

static NSMapTable<NSNumber *, PlasmaViewController *> *controllerRegistryLocked(void) {
    if (!gControllers) {
        gControllers = [NSMapTable strongToWeakObjectsMapTable];
    }
    return gControllers;
}

static PlasmaViewController *lookupController(uint64_t sessionHandle) {
    if (!sessionHandle) return nil;
    os_unfair_lock_lock(&gRegistryLock);
    PlasmaViewController *vc = [controllerRegistryLocked() objectForKey:@(sessionHandle)];
    os_unfair_lock_unlock(&gRegistryLock);
    return vc;
}

void PlasmaIosHostRegisterController(uint64_t sessionHandle, PlasmaViewController *controller) {
    if (!sessionHandle || !controller) return;
    os_unfair_lock_lock(&gRegistryLock);
    [controllerRegistryLocked() setObject:controller forKey:@(sessionHandle)];
    os_unfair_lock_unlock(&gRegistryLock);
}

void PlasmaIosHostUnregisterController(uint64_t sessionHandle) {
    if (!sessionHandle) return;
    os_unfair_lock_lock(&gRegistryLock);
    [controllerRegistryLocked() removeObjectForKey:@(sessionHandle)];
    os_unfair_lock_unlock(&gRegistryLock);
}

static NSString *stringFromSlice(const uint8_t *ptr, uint64_t len) {
    if (!ptr || len == 0 || len > (16uLL << 20)) return nil;
    return [[NSString alloc] initWithBytes:ptr length:(NSUInteger)len encoding:NSUTF8StringEncoding];
}

static uint64_t copyStringToBuffer(NSString *str, uint8_t *out_ptr, uint64_t out_len) {
    if (!str.length) return 0;
    NSData *utf8 = [str dataUsingEncoding:NSUTF8StringEncoding];
    if (!utf8.length) return 0;
    uint64_t n = (uint64_t)utf8.length;
    if (out_ptr && out_len >= n) {
        memcpy(out_ptr, utf8.bytes, (size_t)n);
    }
    return n;
}

static BOOL applyPlasmaFileProtection(NSString *path, BOOL required) {
    if (!path.length) return NO;
    NSFileManager *fm = NSFileManager.defaultManager;
    if (![fm fileExistsAtPath:path]) {
        return !required;
    }
    NSError *attrErr = nil;
    BOOL okAttr = [fm setAttributes:@{ NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication }
                       ofItemAtPath:path
                              error:&attrErr];
    NSError *exclErr = nil;
    NSURL *url = [NSURL fileURLWithPath:path];
    BOOL okExcl = [url setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:&exclErr];
    return okAttr && okExcl;
}

NSURL *PlasmaIosDataDirectoryURL(void) {
    static NSURL *cachedURL = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *appSupport = [[fm URLsForDirectory:NSApplicationSupportDirectory inDomains:NSUserDomainMask] firstObject];
        NSURL *dir = [appSupport URLByAppendingPathComponent:@"Plasma" isDirectory:YES];
        NSError *err = nil;
        NSDictionary *attrs = @{ NSFileProtectionKey: NSFileProtectionCompleteUntilFirstUserAuthentication };
        [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:attrs error:&err];
        if (!err) {
            // Keep local E2EE SQLite database & Olm/Megolm pickles device-local (excluded from iCloud backups)
            // and encrypted at rest until first unlock (matching kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly).
            (void)applyPlasmaFileProtection(dir.path, YES);
        }
        cachedURL = dir;
    });
    return cachedURL;
}

static NSURL *PlasmaIosDownloadsDirectoryURL(void) {
    static NSURL *cachedURL = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSFileManager *fm = NSFileManager.defaultManager;
        NSURL *docs = [[fm URLsForDirectory:NSDocumentDirectory inDomains:NSUserDomainMask] firstObject];
        NSURL *dir = [docs URLByAppendingPathComponent:@"Downloads" isDirectory:YES];
        [fm createDirectoryAtURL:dir withIntermediateDirectories:YES attributes:nil error:nil];
        cachedURL = dir;
    });
    return cachedURL;
}

void plasma_ios_host_wake_ui(uint64_t session_handle) {
    PlasmaViewController *vc = lookupController(session_handle);
    if (vc) {
        [vc wakeDisplayLink];
    }
}

uint64_t plasma_ios_host_open_url(const uint8_t *url_ptr, uint64_t url_len) {
    NSString *raw = stringFromSlice(url_ptr, url_len);
    if (!raw.length) return 0;
    NSURL *url = [NSURL URLWithString:raw];
    if (!url || (![url.scheme.lowercaseString isEqualToString:@"https"] && ![url.scheme.lowercaseString isEqualToString:@"http"])) {
        return 0;
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        [UIApplication.sharedApplication openURL:url options:@{} completionHandler:nil];
    });
    return 1;
}

uint64_t plasma_ios_host_notify(const uint8_t *title_ptr, uint64_t title_len, const uint8_t *body_ptr, uint64_t body_len) {
    static dispatch_once_t authOnce;
    dispatch_once(&authOnce, ^{
        [UNUserNotificationCenter.currentNotificationCenter
            requestAuthorizationWithOptions:(UNAuthorizationOptionAlert | UNAuthorizationOptionSound | UNAuthorizationOptionBadge)
                          completionHandler:^(BOOL granted, NSError * _Nullable error) {
            (void)granted;
            (void)error;
        }];
    });
    NSString *title = stringFromSlice(title_ptr, title_len) ?: @"Plasma";
    NSString *body = stringFromSlice(body_ptr, body_len) ?: @"";
    UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
    content.title = title;
    content.body = body;
    content.sound = UNNotificationSound.defaultSound;
    NSString *ident = [NSString stringWithFormat:@"plasma-%@", NSUUID.UUID.UUIDString];
    UNNotificationRequest *req = [UNNotificationRequest requestWithIdentifier:ident content:content trigger:nil];
    [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:req withCompletionHandler:nil];
    return 1;
}

uint64_t plasma_ios_host_pick_file(uint64_t session_handle, const uint8_t *room_id_ptr, uint64_t room_id_len) {
    NSString *roomId = stringFromSlice(room_id_ptr, room_id_len);
    if (!session_handle || !roomId.length) return 0;
    PlasmaViewController *vc = lookupController(session_handle);
    if (!vc) return 0;
    dispatch_async(dispatch_get_main_queue(), ^{
        [vc presentAttachmentPickerForRoomId:roomId];
    });
    return 1;
}

uint64_t plasma_ios_host_keychain_get(const uint8_t *account_ptr, uint64_t account_len, uint8_t *out_ptr, uint64_t out_len) {
    NSString *account = stringFromSlice(account_ptr, account_len);
    if (!account.length) return UINT64_MAX;
    NSDictionary *query = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kPlasmaKeychainService,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecReturnData: @YES,
        (__bridge id)kSecMatchLimit: (__bridge id)kSecMatchLimitOne,
    };
    CFTypeRef result = NULL;
    OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (status == errSecItemNotFound) {
        if (result) CFRelease(result);
        return 0;
    }
    if (status != errSecSuccess || !result) {
        if (result) CFRelease(result);
        // Distinct sentinel so callers never overwrite an existing key when Keychain is locked/unavailable.
        return UINT64_MAX;
    }
    NSData *data = (__bridge_transfer NSData *)result;
    if (![data isKindOfClass:NSData.class] || data.length == 0) return UINT64_MAX;
    uint64_t n = (uint64_t)data.length;
    if (out_ptr && out_len >= n) {
        memcpy(out_ptr, data.bytes, (size_t)n);
    }
    return n;
}

uint64_t plasma_ios_host_keychain_set(const uint8_t *account_ptr, uint64_t account_len, const uint8_t *hex_ptr, uint64_t hex_len) {
    NSString *account = stringFromSlice(account_ptr, account_len);
    if (!account.length || !hex_ptr || hex_len == 0) return 0;
    NSData *secret = [NSData dataWithBytes:hex_ptr length:(NSUInteger)hex_len];
    NSDictionary *addQuery = @{
        (__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
        (__bridge id)kSecAttrService: kPlasmaKeychainService,
        (__bridge id)kSecAttrAccount: account,
        (__bridge id)kSecValueData: secret,
        (__bridge id)kSecAttrAccessible: (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
    };
    // Never silently overwrite an existing master key; only insert when item is genuinely absent.
    OSStatus status = SecItemAdd((__bridge CFDictionaryRef)addQuery, NULL);
    return status == errSecSuccess ? 1uLL : 0uLL;
}

uint64_t plasma_ios_host_data_dir(uint8_t *out_ptr, uint64_t out_len) {
    return copyStringToBuffer(PlasmaIosDataDirectoryURL().path, out_ptr, out_len);
}

uint64_t plasma_ios_host_downloads_dir(uint8_t *out_ptr, uint64_t out_len) {
    return copyStringToBuffer(PlasmaIosDownloadsDirectoryURL().path, out_ptr, out_len);
}

uint64_t plasma_ios_host_system_is_dark(void) {
    UIUserInterfaceStyle style = UITraitCollection.currentTraitCollection.userInterfaceStyle;
    if (style == UIUserInterfaceStyleUnspecified) {
        return 1uLL;
    }
    return style == UIUserInterfaceStyleDark ? 1uLL : 0uLL;
}

uint64_t plasma_ios_host_tls_roots_pem(uint8_t *out_ptr, uint64_t out_len) {
    static NSData *cachedPem = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        NSURL *url = [NSBundle.mainBundle URLForResource:@"cacert" withExtension:@"pem"];
        if (url) {
            cachedPem = [NSData dataWithContentsOfURL:url];
        }
        if (!cachedPem.length) {
            cachedPem = [NSData dataWithContentsOfFile:@"/etc/ssl/cert.pem"];
        }
    });
    if (!cachedPem.length) return 0uLL;
    uint64_t n = (uint64_t)cachedPem.length;
    if (out_ptr && out_len >= n) {
        memcpy(out_ptr, cachedPem.bytes, (size_t)n);
    }
    return n;
}

uint64_t plasma_ios_host_protect_db_files(const uint8_t *db_path_ptr, uint64_t db_path_len) {
    NSString *dbPath = stringFromSlice(db_path_ptr, db_path_len);
    if (!dbPath.length) return 0uLL;
    NSString *parentDir = [dbPath stringByDeletingLastPathComponent];
    BOOL ok = YES;
    if (parentDir.length) {
        ok = applyPlasmaFileProtection(parentDir, YES) && ok;
    }
    ok = applyPlasmaFileProtection(dbPath, YES) && ok;
    ok = applyPlasmaFileProtection([dbPath stringByAppendingString:@"-wal"], NO) && ok;
    ok = applyPlasmaFileProtection([dbPath stringByAppendingString:@"-shm"], NO) && ok;
    return ok ? 1uLL : 0uLL;
}

/// Strictly foreground-only Apple Music / MediaPlayer now-playing reader (zero private APIs,
/// zero background polling; requests MPMediaLibrary authorization only when the user explicitly
/// enabled music detection and reached this opt-in poller).
uint64_t plasma_ios_host_now_playing(uint8_t *out_ptr, uint64_t out_len) {
    if (![NSThread isMainThread]) return 0uLL;
    if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) return 0uLL;
    MPMediaLibraryAuthorizationStatus auth = MPMediaLibrary.authorizationStatus;
    if (auth == MPMediaLibraryAuthorizationStatusNotDetermined) {
        static dispatch_once_t authReqOnce;
        dispatch_once(&authReqOnce, ^{
            [MPMediaLibrary requestAuthorization:^(MPMediaLibraryAuthorizationStatus status) {
                (void)status;
            }];
        });
        return 0uLL;
    }
    if (auth != MPMediaLibraryAuthorizationStatusAuthorized) return 0uLL;
    MPMusicPlayerController *player = MPMusicPlayerController.systemMusicPlayer;
    if (player.playbackState != MPMusicPlaybackStatePlaying) return 0uLL;
    MPMediaItem *item = player.nowPlayingItem;
    if (!item || !item.title.length) return 0uLL;
    NSString *title = [item.title stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    NSString *artist = [(item.artist ?: @"") stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    NSString *album = [(item.albumTitle ?: @"") stringByReplacingOccurrencesOfString:@"\t" withString:@" "];
    NSString *line = [NSString stringWithFormat:@"playing\t%@\t%@\t%@", title, artist, album];
    return copyStringToBuffer(line, out_ptr, out_len);
}
