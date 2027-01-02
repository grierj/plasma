#include <stdint.h>

// Weak macOS-only host stubs so `blood test cmd/plasma_ios/` links cleanly on macOS
// without requiring UIKit/Security. On iOS targets, `ios/Plasma/PlasmaIosHost.m` provides
// the real implementations and Blood's `ffi.macos` sources are not compiled.
void     plasma_ios_host_wake_ui(uint64_t session_handle) { (void)session_handle; }
uint64_t plasma_ios_host_open_url(const uint8_t *url_ptr, uint64_t url_len) { (void)url_ptr; (void)url_len; return 1uLL; }
uint64_t plasma_ios_host_notify(const uint8_t *t, uint64_t tl, const uint8_t *b, uint64_t bl) { (void)t; (void)tl; (void)b; (void)bl; return 1uLL; }
uint64_t plasma_ios_host_pick_file(uint64_t h, const uint8_t *r, uint64_t rl) { (void)h; (void)r; (void)rl; return 1uLL; }
uint64_t plasma_ios_host_keychain_get(const uint8_t *a, uint64_t al, uint8_t *o, uint64_t ol) { (void)a; (void)al; (void)o; (void)ol; return 0uLL; }
uint64_t plasma_ios_host_keychain_set(const uint8_t *a, uint64_t al, const uint8_t *k, uint64_t kl) { (void)a; (void)al; (void)k; (void)kl; return 1uLL; }
uint64_t plasma_ios_host_data_dir(uint8_t *o, uint64_t ol) { (void)o; (void)ol; return 0uLL; }
uint64_t plasma_ios_host_downloads_dir(uint8_t *o, uint64_t ol) { (void)o; (void)ol; return 0uLL; }
uint64_t plasma_ios_host_system_is_dark(void) { return 1uLL; }
uint64_t plasma_ios_host_tls_roots_pem(uint8_t *o, uint64_t ol) { (void)o; (void)ol; return 0uLL; }
uint64_t plasma_ios_host_protect_db_files(const uint8_t *p, uint64_t pl) { (void)p; (void)pl; return 1uLL; }
uint64_t plasma_ios_host_now_playing(uint8_t *o, uint64_t ol) { (void)o; (void)ol; return 0uLL; }
