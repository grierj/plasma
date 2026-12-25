# plasma.client

Use one database per Matrix account. Open the engine under an Fs provider and close it with `defer plasma.client.PlasmaEngine.close(move engine)`. Restore the saved session before starting a fresh password login. The worker borrows both channel handles. The caller owns their release and should drain events until `.Stopped`.

The engine uses the local Plasma crypto implementation. The store contains the session token, account pickle key, decrypted messages and cached media. Protect the database and its WAL files accordingly. The package has been exercised against the mock homeserver only. The crypto implementation is unaudited.

## Public API

All declarations below are in `namespace plasma.client`. Private fields are omitted.

### lib.blood

```blood
pub fn version() -> str
```

### error.blood

```blood
pub enum Error {
    Crypto { message: str }
    Matrix { err: plasma.matrix.Error }
    Store { err: plasma.store.Error }
    Random { message: str }
    Json { message: str }
    NotLoggedIn
    InvalidState { message: str }
}
```

### engine.blood

```blood
pub linear struct PlasmaEngine {
    pub store: plasma.store.PlasmaStore
    pub mc: plasma.matrix.MatrixClient
    pub e2ee: Option<E2eeManager> = .None
    pub sync_token: Option<str> = .None
    pub connection: plasma.model.ConnectionStatus = .Disconnected
    pub typing_by_room: Map<str, Vec<str>> = Map.new()
}
pub fn PlasmaEngine.open(db_path: str, homeserver: str) -> PlasmaEngine needs { std.sys.Fs } fails { Error }
pub fn PlasmaEngine.close(move e: PlasmaEngine) needs { std.sys.Fs }
pub fn PlasmaEngine.login_password(mut e: PlasmaEngine, homeserver: str, username: str, password: str,
    device_name: str) -> plasma.model.SessionInfo needs { http.Client, std.sys.Fs, std.sys.Random } fails { Error }
pub fn PlasmaEngine.restore_session(mut e: PlasmaEngine) -> bool needs { http.Client, std.sys.Fs, std.sys.Random } fails { Error }
pub fn PlasmaEngine.logout(mut e: PlasmaEngine) needs { http.Client, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.snapshot(mut e: PlasmaEngine) -> plasma.model.UiSnapshot needs { std.sys.Fs } fails { Error }
pub fn PlasmaEngine.fetch_media(mut e: PlasmaEngine, mxc_uri: str) -> Vec<u8>
    needs { http.Client, std.sys.Clock, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.start_sas_verification(mut e: PlasmaEngine, user_id: str, device_id: str) needs { http.Client, std.sys.Clock, std.sys.Fs, std.sys.Random } fails { Error }
pub fn PlasmaEngine.confirm_sas(mut e: PlasmaEngine) needs { http.Client, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.cancel_sas(mut e: PlasmaEngine) needs { http.Client } fails { Error }
```

### actions.blood

```blood
pub fn PlasmaEngine.send_message(mut e: PlasmaEngine, room_id: str, body: str, reply_to: Option<str>) -> str needs { http.Client, std.sys.Clock, std.sys.Fs, std.sys.Random } fails { Error }
pub fn PlasmaEngine.edit_message(mut e: PlasmaEngine, room_id: str, event_id: str, new_body: str) -> str needs { http.Client, std.sys.Clock, std.sys.Fs, std.sys.Random } fails { Error }
pub fn PlasmaEngine.toggle_reaction(mut e: PlasmaEngine, room_id: str, event_id: str, key: str,
    reacted_by_me: bool, my_event_id: Option<str>) needs { http.Client, std.sys.Clock, std.sys.Fs, std.sys.Random } fails { Error }
pub fn PlasmaEngine.redact_message(mut e: PlasmaEngine, room_id: str, event_id: str, reason: str)
    needs { http.Client, std.sys.Clock, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.create_room(mut e: PlasmaEngine, name: str, topic: str, parent_space_id: Option<str>,
    is_encrypted: bool, is_public: bool) -> str needs { http.Client, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.create_space(mut e: PlasmaEngine, name: str, topic: str) -> str needs { http.Client, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.join_room(mut e: PlasmaEngine, room_id_or_alias: str) -> str needs { http.Client, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.leave_room(mut e: PlasmaEngine, room_id: str) needs { http.Client, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.invite_user(mut e: PlasmaEngine, room_id: str, user_id: str) needs { http.Client } fails { Error }
pub fn PlasmaEngine.kick_user(mut e: PlasmaEngine, room_id: str, user_id: str, reason: str) needs { http.Client, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.ban_user(mut e: PlasmaEngine, room_id: str, user_id: str, reason: str) needs { http.Client, std.sys.Fs } fails { Error }
pub fn PlasmaEngine.update_power_levels(mut e: PlasmaEngine, room_id: str, pl: plasma.model.PowerLevels) needs { http.Client, std.sys.Fs } fails { Error }
```

### sync.blood

```blood
pub fn PlasmaEngine.sync_once(mut e: PlasmaEngine, timeout_ms: u64) needs { http.Client, std.sys.Clock, std.sys.Fs, std.sys.Random } fails { Error }
pub fn PlasmaEngine.load_older_messages(mut e: PlasmaEngine, room_id: str, limit: u64) needs { http.Client, std.sys.Fs } fails { Error }
```

### e2ee_manager.blood

```blood
pub struct E2eeManager {
    pub account: plasma.crypto.OlmAccount
    pub pickle_key: [u8; 32]
    pub user_id: str
    pub device_id: str
    pub keys_uploaded: bool = false
    pub sas_session: Option<plasma.crypto.SasSession> = .None
    pub sas_state: Option<plasma.model.SasVerificationState> = .None
}
pub fn E2eeManager.open(mut store: plasma.store.PlasmaStore, user_id: str, device_id: str) -> E2eeManager
    needs { std.sys.Fs, std.sys.Random } fails { Error }
pub fn own_fingerprint(mgr: E2eeManager) -> str
pub fn ensure_keys_uploaded(mut mgr: E2eeManager, mut mc: plasma.matrix.MatrixClient,
    mut store: plasma.store.PlasmaStore, min_otks: u64) needs { http.Client, std.sys.Fs, std.sys.Random } fails { Error }
pub fn replenish_otks_if_needed(mut mgr: E2eeManager, mut mc: plasma.matrix.MatrixClient,
    mut store: plasma.store.PlasmaStore, otks_count: Map<str, u64>) needs { http.Client, std.sys.Fs, std.sys.Random } fails { Error }
pub fn query_and_store_devices(mut mgr: E2eeManager, mut mc: plasma.matrix.MatrixClient,
    mut store: plasma.store.PlasmaStore, user_ids: [str]) needs { http.Client, std.sys.Fs } fails { Error }
```

### outbound.blood

```blood
pub fn encrypt_room_event(mut mgr: E2eeManager, mut mc: plasma.matrix.MatrixClient, mut store: plasma.store.PlasmaStore,
    room_id: str, event_type: str, content_json: str, member_user_ids: [str], now_ms: i64) -> (str, str, str, str) needs { http.Client, std.sys.Fs, std.sys.Random } fails { Error }
pub fn invalidate_outbound_session(mut store: plasma.store.PlasmaStore, room_id: str) needs { std.sys.Fs } fails { Error }
```

### inbound.blood

```blood
pub fn process_to_device(mut mgr: E2eeManager, mut mc: plasma.matrix.MatrixClient, mut store: plasma.store.PlasmaStore,
    events: [plasma.matrix.RawMatrixEvent], now_ms: i64) -> bool needs { http.Client, std.sys.Fs, std.sys.Random } fails { Error }
pub fn try_decrypt_event(mut mgr: E2eeManager, mut store: plasma.store.PlasmaStore, room_id: str, sender_key: str,
    session_id: str, ciphertext: str) -> Option<str> needs { std.sys.Fs } fails { Error }
pub fn retry_undecrypted_events(mut mgr: E2eeManager, mut store: plasma.store.PlasmaStore, room_id: str) needs { std.sys.Fs } fails { Error }
```

### projector.blood

```blood
pub fn project_snapshot(mut store: plasma.store.PlasmaStore, session: Option<plasma.model.SessionInfo>,
    connection: plasma.model.ConnectionStatus, own_fingerprint: str, typing_by_room: Map<str, Vec<str>>,
    sas: Option<plasma.model.SasVerificationState>) -> plasma.model.UiSnapshot needs { std.sys.Fs } fails { Error }
```

### worker.blood

```blood
pub enum EngineCmd {
    Login { homeserver: str, username: str, password: str }
    RestoreSession
    Logout
    SyncNow
    SendMessage { room_id: str, body: str, reply_to: Option<str> }
    EditMessage { room_id: str, event_id: str, new_body: str }
    ToggleReaction { room_id: str, event_id: str, key: str, reacted_by_me: bool, my_event_id: Option<str> }
    RedactMessage { room_id: str, event_id: str }
    CreateRoom { name: str, topic: str, parent_space_id: Option<str>, is_encrypted: bool, is_public: bool }
    CreateSpace { name: str, topic: str }
    JoinRoom { room_id_or_alias: str }
    LeaveRoom { room_id: str }
    InviteMember { room_id: str, user_id: str }
    KickMember { room_id: str, user_id: str }
    BanMember { room_id: str, user_id: str }
    UpdatePowerLevels { room_id: str, power_levels: plasma.model.PowerLevels }
    LoadOlder { room_id: str }
    StartVerification { user_id: str, device_id: str }
    ConfirmSas
    CancelSas
    FetchMedia { mxc_uri: str }
    Shutdown
}
pub enum EngineEvent {
    Snapshot(plasma.model.UiSnapshot)
    LoginFailed { message: str }
    Error { message: str }
    MediaReady { mxc_uri: str, data: Vec<u8> }
    LoggedOut
    Stopped
}
pub fn run_worker(db_path: str, default_homeserver: str, cmd_rx: std.sync.Channel<EngineCmd>,
    evt_tx: std.sync.Sink<EngineEvent>) needs { http.Client, std.sys.Clock, std.sys.Fs, std.sys.Random }
```

## Blood 0.0.22 verification

The three lint advisories concern positional parameters in the requested public API. All three commands exited with status 0.

```text
$ blood check --db .blood/store-client --all-errors pkg/client/
ok: check

$ blood lint --db .blood/store-client pkg/client/
plasma.client.PlasmaEngine.create_room: advice lint[bool_param_flag] (plasma.client.PlasmaEngine.create_room): public function `plasma.client.PlasmaEngine.create_room` takes 2 `bool` parameters (bare `fn` without `priv` is public API); multiple boolean flags are easy to transpose at call sites | fix: mark an internal helper `priv fn`, or group the flags into a named struct or an enum that makes invalid combinations unrepresentable
plasma.client.PlasmaEngine.login_password: advice lint[swappable_str_params] (plasma.client.PlasmaEngine.login_password): function `plasma.client.PlasmaEngine.login_password` takes 4 consecutive `str` parameters; adjacent strings are easy to transpose at call sites | fix: group related string arguments into a named struct or wrap distinct roles in newtypes
plasma.client.try_decrypt_event: advice lint[swappable_str_params] (plasma.client.try_decrypt_event): function `plasma.client.try_decrypt_event` takes 4 consecutive `str` parameters; adjacent strings are easy to transpose at call sites | fix: group related string arguments into a named struct or wrap distinct roles in newtypes

$ blood test --db .blood/store-client pkg/client/
ok listed=0 picked=7 executed=7 passed=7 failed=0 skipped=0 refused=0
```
