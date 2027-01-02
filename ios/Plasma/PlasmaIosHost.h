#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>

@class PlasmaViewController;

NS_ASSUME_NONNULL_BEGIN

/// Registers/unregisters the active PlasmaViewController for thread-safe UI wakeups and modal pickers.
void PlasmaIosHostRegisterController(uint64_t sessionHandle, PlasmaViewController *controller);
void PlasmaIosHostUnregisterController(uint64_t sessionHandle);

/// Returns the app's sandboxed `Application Support/Plasma` URL (excluded from iCloud backup).
NSURL *PlasmaIosDataDirectoryURL(void);

/// C ABI symbols imported by `cmd/plasma_ios/host.blood` (`extern service IosHost`).
void     plasma_ios_host_wake_ui(uint64_t session_handle);
uint64_t plasma_ios_host_open_url(const uint8_t *url_ptr, uint64_t url_len);
uint64_t plasma_ios_host_notify(const uint8_t *title_ptr, uint64_t title_len, const uint8_t *body_ptr, uint64_t body_len);
uint64_t plasma_ios_host_pick_file(uint64_t session_handle, const uint8_t *room_id_ptr, uint64_t room_id_len);
uint64_t plasma_ios_host_keychain_get(const uint8_t *account_ptr, uint64_t account_len, uint8_t *out_ptr, uint64_t out_len);
uint64_t plasma_ios_host_keychain_set(const uint8_t *account_ptr, uint64_t account_len, const uint8_t *hex_ptr, uint64_t hex_len);
uint64_t plasma_ios_host_data_dir(uint8_t *out_ptr, uint64_t out_len);
uint64_t plasma_ios_host_downloads_dir(uint8_t *out_ptr, uint64_t out_len);
uint64_t plasma_ios_host_system_is_dark(void);
uint64_t plasma_ios_host_tls_roots_pem(uint8_t *out_ptr, uint64_t out_len);
uint64_t plasma_ios_host_protect_db_files(const uint8_t *db_path_ptr, uint64_t db_path_len);
/// Foreground-only opt-in Apple Music/MediaPlayer now-playing metadata (`playing\ttitle\tartist\talbum`).
uint64_t plasma_ios_host_now_playing(uint8_t *out_ptr, uint64_t out_len);

NS_ASSUME_NONNULL_END
