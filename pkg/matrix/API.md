# plasma.matrix

The client runs under an `http.Client` provider. Use HTTPS for homeservers. For local tests with a live HTTP provider, set `allow_insecure_local` on the client and configure the provider to accept loopback HTTP. Session restoration copies the server, user ID, device ID and access token. It resets local transport options and the in-memory transaction counter.

## In-memory tests

```blood
let hs = plasma.matrix.MockHomeserver.new("matrix.test")
defer plasma.matrix.MockHomeserver.close(move hs)
provide { plasma.matrix.MockMatrixHttp(hs) } {
    let c = plasma.matrix.MatrixClient.new("https://matrix.test")
    let session = plasma.matrix.login_password(mut c, "alice", "secret", "Desktop")?
    assert session.user_id == "@alice:matrix.test"
}
```

Both layers borrow their handles. Use `hs.share()` to obtain another handle to the same state and close each handle once. Provide `plasma.matrix.MockMatrixApp(hs)` for `http.call` or `http.serve`.

The mock registers a password on first login and treats a login token as a username or MXID. Use test credentials only. Sync returns immediately, uses sequence numbers for event timestamps and drains the requesting device's queue. Mock thumbnails return the original media bytes. The mock does not implement full homeserver authorization or event validation.

## Public declarations

### Version

```blood
pub fn version() -> str
```

### Failures

```blood
pub enum Error {
    Http { message: str }
    Api { status: u16, errcode: str, error: str, retry_after_ms: Option<u64> }
    Json { message: str }
    InvalidUrl { message: str }
    AuthRequired
    DiscoveryFailed { message: str }
}
pub fn parse_api_error(status: u16, raw_json: str) -> Error
```

### Client and transport

```blood
pub struct MatrixClient {
    pub homeserver: str
    pub access_token: Option<str> = .None
    pub user_id: Option<str> = .None
    pub device_id: Option<str> = .None
    pub txn_counter: u64 = 0
    pub allow_insecure_local: bool = false
}
pub fn MatrixClient.new(homeserver: str) -> MatrixClient
pub fn MatrixClient.from_session(sess: plasma.model.SessionInfo) -> MatrixClient
pub fn to_session(c: MatrixClient) -> Option<plasma.model.SessionInfo>
pub fn next_txn_id(mut c: MatrixClient) -> str
pub fn build_url(c: MatrixClient, path: str, query: str) -> str
pub fn request_bytes(mut c: MatrixClient, method: http.Method, path: str, query: str,
    body: Option<http.ClientBody>, content_type: Option<str>) -> Vec<u8> needs { http.Client } fails { Error }
pub fn request_json(mut c: MatrixClient, method: http.Method, path: str, query: str,
    body_json: Option<str>) -> str needs { http.Client } fails { Error }
```

### Discovery and sessions

```blood
pub struct ServerCapabilities {
    pub versions: Vec<str> = []
    pub unstable_features: Map<str, bool> = Map.new()
    pub supports_sliding_sync: bool = false
    pub supports_cross_signing: bool = false
}
pub fn discover_homeserver(domain_or_user_id: str) -> str needs { http.Client } fails { Error }
pub fn versions(c: MatrixClient) -> Vec<str> needs { http.Client } fails { Error }
pub fn server_capabilities(c: MatrixClient) -> ServerCapabilities needs { http.Client } fails { Error }
pub fn login_flows(c: MatrixClient) -> Vec<str> needs { http.Client } fails { Error }
pub fn login_password(mut c: MatrixClient, username: str, password: str, device_display_name: str) -> plasma.model.SessionInfo needs { http.Client } fails { Error }
pub fn login_token(mut c: MatrixClient, token: str, device_display_name: str) -> plasma.model.SessionInfo needs { http.Client } fails { Error }
pub fn whoami(c: MatrixClient) -> (str, Option<str>) needs { http.Client } fails { Error }
pub fn logout(mut c: MatrixClient) needs { http.Client } fails { Error }
```

### Sync

```blood
pub struct SyncParams {
    pub since: Option<str> = .None
    pub timeout_ms: u64 = 30000
    pub set_presence: str = "online"
    pub filter: Option<str> = .None
}
pub struct RawMatrixEvent {
    pub event_type: str
    pub event_id: str = ""
    pub sender: str = ""
    pub state_key: Option<str> = .None
    pub origin_server_ts: i64 = 0
    pub content_json: str = "{}"
    pub raw_json: str = "{}"
    pub redacts: Option<str> = .None
}
pub struct JoinedRoomSync {
    pub room_id: str
    pub state_events: Vec<RawMatrixEvent>
    pub timeline_events: Vec<RawMatrixEvent>
    pub timeline_limited: bool
    pub prev_batch: Option<str>
    pub ephemeral_events: Vec<RawMatrixEvent>
    pub notification_count: u64
    pub highlight_count: u64
}
pub struct InvitedRoomSync {
    pub room_id: str
    pub invite_state: Vec<RawMatrixEvent>
}
pub struct LeftRoomSync {
    pub room_id: str
    pub state_events: Vec<RawMatrixEvent>
    pub timeline_events: Vec<RawMatrixEvent>
}
pub struct SyncResponse {
    pub next_batch: str
    pub joined: Vec<JoinedRoomSync>
    pub invited: Vec<InvitedRoomSync>
    pub left: Vec<LeftRoomSync>
    pub account_data: Vec<RawMatrixEvent>
    pub to_device: Vec<RawMatrixEvent>
    pub device_lists_changed: Vec<str>
    pub device_lists_left: Vec<str>
    pub otks_count: Map<str, u64>
    pub presence_events: Vec<RawMatrixEvent> = []
    pub knocked: Vec<InvitedRoomSync> = []
}
pub struct ReceiptEvent {
    pub event_id: str
    pub receipt_type: str
    pub user_id: str
    pub ts: i64 = 0
    pub thread_id: Option<str> = .None
}
pub struct SlidingSyncParams {
    pub pos: Option<str> = .None
    pub timeout_ms: u64 = 1000
    pub timeline_limit: u64 = 20
}
pub fn parse_read_receipts(ev: RawMatrixEvent) -> Vec<ReceiptEvent>
pub fn parse_sync_response(raw_json: str) -> SyncResponse fails { Error }
pub fn sync(mut c: MatrixClient, params: SyncParams) -> SyncResponse needs { http.Client } fails { Error }
pub fn parse_sliding_sync_response(raw_json: str) -> SyncResponse fails { Error }
pub fn sliding_sync(mut c: MatrixClient, params: SlidingSyncParams) -> SyncResponse needs { http.Client } fails { Error }
```

### Rooms, spaces and profiles

```blood
pub fn send_state_event(mut c: MatrixClient, room_id: str, event_type: str, state_key: str, content_json: str) -> str needs { http.Client } fails { Error }
pub fn send_event(mut c: MatrixClient, room_id: str, event_type: str, content_json: str) -> str needs { http.Client } fails { Error }
pub fn send_message(mut c: MatrixClient, room_id: str, body: str, formatted_html: Option<str>, msgtype: str,
    reply_to: Option<str>, thread_root: Option<str>) -> str needs { http.Client } fails { Error }
pub fn send_edit(mut c: MatrixClient, room_id: str, original_event_id: str, new_body: str,
    formatted_html: Option<str>) -> str needs { http.Client } fails { Error }
pub fn send_reaction(mut c: MatrixClient, room_id: str, event_id: str, key: str) -> str needs { http.Client } fails { Error }
pub fn send_encrypted(mut c: MatrixClient, room_id: str, algorithm: str, sender_key: str, ciphertext: str,
    session_id: str, device_id: str) -> str needs { http.Client } fails { Error }
pub struct EncryptedEventPayload {
    pub algorithm: str
    pub sender_key: str
    pub ciphertext: str
    pub session_id: str
    pub device_id: str
    pub relates_to_json: Option<str> = .None
}
pub fn send_encrypted_with_relates(mut c: MatrixClient, room_id: str,
    payload: EncryptedEventPayload) -> str needs { http.Client } fails { Error }
pub fn redact_event(mut c: MatrixClient, room_id: str, event_id: str, reason: str) -> str needs { http.Client } fails { Error }
pub struct MessagesPage {
    pub start: str
    pub end: Option<str>
    pub chunk: Vec<RawMatrixEvent>
}
pub fn get_messages(mut c: MatrixClient, room_id: str, from_token: str, backward: bool, limit: u64) -> MessagesPage needs { http.Client } fails { Error }
pub fn get_room_state(mut c: MatrixClient, room_id: str) -> Vec<RawMatrixEvent> needs { http.Client } fails { Error }
pub fn get_members(mut c: MatrixClient, room_id: str) -> Vec<RawMatrixEvent> needs { http.Client } fails { Error }
pub struct CreateRoomRequest {
    pub name: str
    pub topic: str = ""
    pub is_public: bool = false
    pub is_direct: bool = false
    pub is_space: bool = false
    pub enable_encryption: bool = true
    pub invite: Vec<str> = []
    pub room_alias_name: Option<str> = .None
}
pub fn create_room(mut c: MatrixClient, req: CreateRoomRequest) -> str needs { http.Client } fails { Error }
pub fn join_room(mut c: MatrixClient, room_id_or_alias: str) -> str needs { http.Client } fails { Error }
pub fn leave_room(mut c: MatrixClient, room_id: str) needs { http.Client } fails { Error }
pub fn invite_user(mut c: MatrixClient, room_id: str, user_id: str) needs { http.Client } fails { Error }
pub fn kick_user(mut c: MatrixClient, room_id: str, user_id: str, reason: str) needs { http.Client } fails { Error }
pub fn ban_user(mut c: MatrixClient, room_id: str, user_id: str, reason: str) needs { http.Client } fails { Error }
pub fn set_room_name(mut c: MatrixClient, room_id: str, name: str) needs { http.Client } fails { Error }
pub fn set_room_topic(mut c: MatrixClient, room_id: str, topic: str) needs { http.Client } fails { Error }
pub fn set_power_levels(mut c: MatrixClient, room_id: str, pl: plasma.model.PowerLevels) needs { http.Client } fails { Error }
pub fn set_space_child(mut c: MatrixClient, space_id: str, child_id: str, via: Vec<str>, order: str,
    suggested: bool) needs { http.Client } fails { Error }
pub fn set_typing(mut c: MatrixClient, room_id: str, typing: bool, timeout_ms: u64) needs { http.Client } fails { Error }
pub fn send_read_receipt(mut c: MatrixClient, room_id: str, event_id: str) needs { http.Client } fails { Error }
pub struct UserProfile {
    pub display_name: Option<str>
    pub avatar_url: Option<str>
}
pub fn get_profile(mut c: MatrixClient, user_id: str) -> UserProfile needs { http.Client } fails { Error }
pub struct SearchResultItem {
    pub rank: f64 = 0.0
    pub room_id: str = ""
    pub event: RawMatrixEvent
}
pub struct SearchResponse {
    pub count: u64 = 0
    pub next_batch: Option<str> = .None
    pub results: Vec<SearchResultItem> = []
}
pub struct PublicRoomInfo {
    pub room_id: str
    pub name: Option<str> = .None
    pub topic: Option<str> = .None
    pub canonical_alias: Option<str> = .None
    pub avatar_url: Option<str> = .None
    pub num_joined_members: u64 = 0
    pub join_rule: str = "public"
    pub world_readable: bool = false
    pub guest_can_join: bool = false
}
pub struct LinkPreviewInfo {
    pub title: Option<str> = .None
    pub description: Option<str> = .None
    pub image_url: Option<str> = .None
    pub site_name: Option<str> = .None
    pub image_width: u64 = 0
    pub image_height: u64 = 0
}
pub fn set_pinned_events(mut c: MatrixClient, room_id: str, event_ids: [str]) -> str needs { http.Client } fails { Error }
pub fn get_relations(mut c: MatrixClient, room_id: str, event_id: str, rel_type: Option<str>,
    from_token: str, limit: u64) -> MessagesPage needs { http.Client } fails { Error }
pub fn get_threads(mut c: MatrixClient, room_id: str, from_token: str, limit: u64) -> MessagesPage needs { http.Client } fails { Error }
pub fn search_events(mut c: MatrixClient, query: str, room_ids: [str], limit: u64) -> SearchResponse needs { http.Client } fails { Error }
pub fn knock_room(mut c: MatrixClient, room_id_or_alias: str, reason: str) -> str needs { http.Client } fails { Error }
pub fn get_public_rooms(mut c: MatrixClient, search_term: str, limit: u64) -> Vec<PublicRoomInfo> needs { http.Client } fails { Error }
pub fn get_space_hierarchy(mut c: MatrixClient, space_id: str, limit: u64) -> str needs { http.Client } fails { Error }
pub fn set_room_alias(mut c: MatrixClient, alias: str, room_id: str) needs { http.Client } fails { Error }
pub fn resolve_room_alias(c: MatrixClient, alias: str) -> (str, Vec<str>) needs { http.Client } fails { Error }
pub fn set_join_rule(mut c: MatrixClient, room_id: str, join_rule: str) needs { http.Client } fails { Error }
pub fn set_display_name(mut c: MatrixClient, user_id: str, display_name: str) needs { http.Client } fails { Error }
pub fn set_avatar_url(mut c: MatrixClient, user_id: str, mxc_url: str) needs { http.Client } fails { Error }
pub fn set_presence(mut c: MatrixClient, user_id: str, presence: str, status_msg: str) needs { http.Client } fails { Error }
pub fn get_presence(c: MatrixClient, user_id: str) -> (str, str) needs { http.Client } fails { Error }
pub fn get_push_rules(c: MatrixClient) -> str needs { http.Client } fails { Error }
pub fn set_room_push_level(mut c: MatrixClient, room_id: str, level: str) needs { http.Client } fails { Error }
pub fn fetch_url_preview(c: MatrixClient, url: str) -> LinkPreviewInfo needs { http.Client } fails { Error }
```

### Cross-signing, key backup and account data

```blood
pub struct CrossSigningUpload {
    pub master_json: str
    pub self_signing_json: str
    pub user_signing_json: str
    pub user_id: Option<str> = .None
    pub password: Option<str> = .None
}
pub struct KeyQueryResponse {
    pub device_keys_json: str = "{}"
    pub master_keys_json: str = "{}"
    pub self_signing_keys_json: str = "{}"
    pub user_signing_keys_json: str = "{}"
    pub raw_json: str = "{}"
}
pub fn upload_cross_signing_keys(mut c: MatrixClient, req: CrossSigningUpload) needs { http.Client } fails { Error }
pub fn upload_key_signatures(mut c: MatrixClient, signatures_map_json: str) -> str needs { http.Client } fails { Error }
pub fn query_keys_full(mut c: MatrixClient, user_ids: [str]) -> KeyQueryResponse needs { http.Client } fails { Error }
pub struct BackupVersionInfo {
    pub version: str
    pub algorithm: str
    pub auth_data_json: str
    pub count: u64 = 0
    pub etag: str = ""
}
pub fn create_key_backup_version(mut c: MatrixClient, algorithm: str, auth_data_json: str) -> str needs { http.Client } fails { Error }
pub fn get_key_backup_version(c: MatrixClient, version: Option<str>) -> Option<BackupVersionInfo> needs { http.Client } fails { Error }
pub fn put_backup_keys(mut c: MatrixClient, version: str, rooms_json: str) -> (u64, str) needs { http.Client } fails { Error }
pub fn get_backup_keys(c: MatrixClient, version: str) -> str needs { http.Client } fails { Error }
pub fn set_account_data(mut c: MatrixClient, event_type: str, content_json: str) needs { http.Client } fails { Error }
pub fn get_account_data(c: MatrixClient, event_type: str) -> Option<str> needs { http.Client } fails { Error }
pub fn set_room_account_data(mut c: MatrixClient, room_id: str, event_type: str, content_json: str) needs { http.Client } fails { Error }
pub fn get_room_account_data(c: MatrixClient, room_id: str, event_type: str) -> Option<str> needs { http.Client } fails { Error }
```

### VoIP and MatrixRTC

```blood
pub struct TurnServerInfo {
    pub username: str = ""
    pub password: str = ""
    pub uris: Vec<str> = []
    pub ttl: u64 = 0
}
pub struct CallMemberParams {
    pub room_id: str
    pub user_id: str
    pub device_id: str
    pub call_id: str
    pub focus_url: str
    pub expires_ms: u64 = 3600000
    pub active: bool = true
}
pub fn get_turn_server(c: MatrixClient) -> TurnServerInfo needs { http.Client } fails { Error }
pub fn discover_rtc_foci(c: MatrixClient) -> Vec<str> needs { http.Client } fails { Error }
pub fn send_call_member_state(mut c: MatrixClient, params: CallMemberParams) -> str needs { http.Client } fails { Error }
```

### Device keys and messaging

```blood
pub fn upload_keys(mut c: MatrixClient, device_keys_json: Option<str>, one_time_keys_json: Option<str>) -> Map<str, u64> needs { http.Client } fails { Error }
pub fn query_keys(mut c: MatrixClient, user_ids: [str]) -> str needs { http.Client } fails { Error }
pub fn claim_keys(mut c: MatrixClient, one_time_keys_map_json: str) -> str needs { http.Client } fails { Error }
pub fn send_to_device(mut c: MatrixClient, event_type: str, txn_id: str, messages_json: str) needs { http.Client } fails { Error }
```

### Media

```blood
pub fn upload_media(mut c: MatrixClient, content_type: str, filename: str, data: Vec<u8>) -> str needs { http.Client } fails { Error }
pub fn download_media(mut c: MatrixClient, mxc_uri: str) -> Vec<u8> needs { http.Client } fails { Error }
pub fn download_thumbnail(mut c: MatrixClient, mxc_uri: str, width: u32, height: u32, method: str) -> Vec<u8> needs { http.Client } fails { Error }
```

### Mock homeserver

```blood
pub struct MockHomeserver
pub fn MockHomeserver.new(server_name: str) -> MockHomeserver
pub fn MockHomeserver.share(hs: MockHomeserver) -> MockHomeserver
pub fn MockHomeserver.close(move hs: MockHomeserver)
pub fn handle_request(hs: MockHomeserver, method: http.Method, target: str, auth_header: Option<str>,
    content_type: Option<str>, body: [u8]) -> (u16, str, Vec<u8>)
```

### HTTP adapters

```blood
pub layer MockMatrixHttp(hs: MockHomeserver): http.Client
pub layer MockMatrixApp(hs: MockHomeserver): http.App
```
