# plasma.crypto

Blood 0.0.22, package version 0.1.0. The package requires no host capabilities or workspace dependencies. Its cryptography and the Blood standard library have not been audited for production use.

## Integration notes

- Supply independent cryptographically random keys, seeds and ratchet secrets. Never reuse a key and counter pair for CTR encryption. The attachment IV consists of an eight-byte nonce followed by eight zero bytes. Secret storage clears the high bit of byte eight.
- Authenticate the expected peer identity before creating an Olm session. Bind sender and recipient identities in the encrypted payload. A PreKey message wraps a normal message with its own eight-byte MAC, as defined by the [Olm specification](https://spec.matrix.org/latest/olm-megolm/olm/#pre-key-messages). Successful inbound creation consumes the matching one-time key. Fallback keys remain usable. Each session keeps up to five receive chains and 40 skipped message keys and rejects a gap over 2,000 messages.
- Verify the origin of a [Megolm](https://spec.matrix.org/latest/olm-megolm/megolm/) session key. Export keys are unsigned. Callers must detect replays using the authenticated message index and event identity. Rotate before the 32-bit counter is exhausted.
- Store pickles under a high-entropy key. The versioned, type-specific format is local to Plasma and incompatible with libolm pickles. Encryption is deterministic, so repeated snapshots of identical state are identifiable. Persist updated state atomically and prevent rollback.
- The requested UTF-16 key ordering differs from the [Matrix appendix](https://spec.matrix.org/latest/appendices/#canonical-json) for comparisons between supplementary characters and U+E000 through U+FFFF. Such signatures can differ across clients.
- SAS helpers take the protocol-specific info string from the caller. Use the [Matrix client-server specification](https://spec.matrix.org/latest/client-server-api/#short-authentication-string-sas-verification) to construct that string. Compare received commitments and MACs with `std.crypto.ct_eq`.

## Public declarations

Signatures from `blood map --db .blood/store-crypto --sig pkg/crypto/`, expanded with public fields and variants. Private storage is omitted.

### aes256.blood

```blood
pub struct Aes256Key
pub fn Aes256Key.decrypt_block(k: Aes256Key, block: [u8; 16]) -> [u8; 16]
pub fn Aes256Key.encrypt_block(k: Aes256Key, block: [u8; 16]) -> [u8; 16]
pub fn Aes256Key.new(key: [u8; 32]) -> Aes256Key
pub fn Aes256Key.wipe(mut k: Aes256Key)
pub fn aes256_cbc_decrypt(key: [u8; 32], iv: [u8; 16], cipher: [u8]) -> Vec<u8> fails { OlmError }
pub fn aes256_cbc_encrypt(key: [u8; 32], iv: [u8; 16], plain: [u8]) -> Vec<u8>
pub fn aes256_ctr_xor(key: [u8; 32], iv: [u8; 16], data: [u8]) -> Vec<u8>
```

### canonical_json.blood

```blood
pub fn canonicalize(v: std.json.Value) -> str fails { OlmError }
pub fn canonicalize_for_signing(v: std.json.Value) -> str fails { OlmError }
pub fn canonicalize_str(json: str) -> str fails { OlmError }
pub fn sign_json(json_str: str, entity_id: str, key_id: str, ed25519_seed: [u8; 32]) -> str fails { OlmError }
pub fn verify_json(json_str: str, entity_id: str, key_id: str, ed25519_pub: [u8; 32]) -> bool
```

### lib.blood

```blood
impl Eq for plasma.crypto.OlmError
@derive(Copy)
pub enum OlmError {
    InvalidEncoding
    InvalidLength
    InvalidPadding
    InvalidKey
    InvalidMessage
    InvalidSignature
    InvalidMac
    UnknownKey
    UnknownIndex
    IndexOverflow
    InvalidPickle
}
impl Show for plasma.crypto.OlmError
pub fn version() -> str
```

### megolm.blood

```blood
pub struct DecryptedGroupMessage { pub plaintext: Vec<u8>, pub message_index: u32 }
pub struct InboundGroupSession
pub fn InboundGroupSession.decrypt(mut s: InboundGroupSession, ciphertext_b64: str) -> DecryptedGroupMessage fails { OlmError }
pub fn InboundGroupSession.export_at(s: InboundGroupSession, index: u32) -> str fails { OlmError }
pub fn InboundGroupSession.first_known_index(s: InboundGroupSession) -> u32
pub fn InboundGroupSession.from_export_key(b64: str) -> InboundGroupSession fails { OlmError }
pub fn InboundGroupSession.from_session_key(b64: str) -> InboundGroupSession fails { OlmError }
pub fn InboundGroupSession.pickle(s: InboundGroupSession, key: [u8]) -> str
pub fn InboundGroupSession.session_id(s: InboundGroupSession) -> str
pub fn InboundGroupSession.unpickle(key: [u8], b64: str) -> InboundGroupSession fails { OlmError }
pub struct MegolmRatchet
pub fn MegolmRatchet.advance(mut r: MegolmRatchet) fails { OlmError }
pub fn MegolmRatchet.advance_to(mut r: MegolmRatchet, target: u32) fails { OlmError }
pub fn MegolmRatchet.derive_keys(r: MegolmRatchet) -> ([u8; 32], [u8; 32], [u8; 16])
pub fn MegolmRatchet.message_index(r: MegolmRatchet) -> u32
pub fn MegolmRatchet.new(ratchet_bytes: [u8; 128], counter: u32) -> MegolmRatchet
pub struct OutboundGroupSession
pub fn OutboundGroupSession.encrypt(mut s: OutboundGroupSession, plaintext: [u8]) -> str fails { OlmError }
pub fn OutboundGroupSession.message_index(s: OutboundGroupSession) -> u32
pub fn OutboundGroupSession.new(ratchet_bytes: [u8; 128], signing_seed: [u8; 32]) -> OutboundGroupSession
pub fn OutboundGroupSession.pickle(s: OutboundGroupSession, key: [u8]) -> str
pub fn OutboundGroupSession.session_id(s: OutboundGroupSession) -> str
pub fn OutboundGroupSession.session_key(s: OutboundGroupSession) -> str
pub fn OutboundGroupSession.unpickle(key: [u8], b64: str) -> OutboundGroupSession fails { OlmError }
```

### olm.blood

```blood
pub struct OlmAccount
pub fn OlmAccount.fallback_key_json(acct: OlmAccount) -> str
pub fn OlmAccount.generate_fallback_key(mut acct: OlmAccount, secret: [u8; 32]) fails { OlmError }
pub fn OlmAccount.generate_one_time_keys(mut acct: OlmAccount, count: u64, rng_bytes: [u8]) fails { OlmError }
pub fn OlmAccount.identity_curve25519_b64(acct: OlmAccount) -> str
pub fn OlmAccount.identity_ed25519_b64(acct: OlmAccount) -> str
pub fn OlmAccount.identity_keys_json(acct: OlmAccount) -> str
pub fn OlmAccount.mark_keys_as_published(mut acct: OlmAccount)
pub fn OlmAccount.new(rng_64: [u8; 64]) -> OlmAccount
pub fn OlmAccount.one_time_keys_json(acct: OlmAccount) -> str
pub fn OlmAccount.pickle(acct: OlmAccount, key: [u8]) -> str
pub fn OlmAccount.remove_one_time_key(mut acct: OlmAccount, pub_key: [u8; 32]) -> bool
pub fn OlmAccount.sign(acct: OlmAccount, msg: [u8]) -> str
pub fn OlmAccount.unpickle(key: [u8], b64: str) -> OlmAccount fails { OlmError }
pub fn OlmAccount.unpublished_otk_count(acct: OlmAccount) -> u64
pub struct OlmMessage { pub msg_type: u8, pub body: str }
pub struct OlmSession
pub fn OlmSession.create_inbound(mut acct: OlmAccount, their_identity_b64: str, prekey_body_b64: str) -> (OlmSession, Vec<u8>) fails { OlmError }
pub fn OlmSession.create_outbound(acct: OlmAccount, their_identity_b64: str, their_otk_b64: str, base_secret: [u8; 32], ratchet_secret: [u8; 32]) -> OlmSession fails { OlmError }
pub fn OlmSession.decrypt(mut s: OlmSession, msg: OlmMessage) -> Vec<u8> fails { OlmError }
pub fn OlmSession.encrypt(mut s: OlmSession, plaintext: [u8], next_ratchet_secret: [u8; 32]) -> OlmMessage fails { OlmError }
pub fn OlmSession.has_received_message(s: OlmSession) -> bool
pub fn OlmSession.matches_inbound(s: OlmSession, their_identity_b64: str, prekey_body_b64: str) -> bool
pub fn OlmSession.pickle(s: OlmSession, key: [u8]) -> str
pub fn OlmSession.session_id(s: OlmSession) -> str
pub fn OlmSession.unpickle(key: [u8], b64: str) -> OlmSession fails { OlmError }
```

### protobuf.blood

```blood
@derive(Copy)
pub enum Field {
    Varint { number: u32, value: u64 }
    Bytes { number: u32, data: [u8] }
}
pub fn next_field(data: [u8], mut at: u64) -> Option<Field> from { data } fails { OlmError }
pub fn read_varint(data: [u8], mut at: u64) -> u64 fails { OlmError }
pub fn write_bytes_field(mut out: Vec<u8>, number: u32, data: [u8]) requires number > 0 && number <= 0x1fffffff
pub fn write_varint(mut out: Vec<u8>, value: u64)
pub fn write_varint_field(mut out: Vec<u8>, number: u32, value: u64) requires number > 0 && number <= 0x1fffffff
```

### sas.blood

```blood
impl Eq for plasma.crypto.SasEmojiPair
pub const SAS_EMOJIS: [SasEmojiPair; 64]
pub struct SasEmojiPair { pub symbol: str, pub description: str }
@derive(Copy)
pub struct SasSession
pub fn SasSession.compute_shared_secret(s: SasSession, peer_pub_b64: str) -> [u8; 32] fails { OlmError }
pub fn SasSession.new(secret: [u8; 32]) -> SasSession
pub fn SasSession.public_key_b64(s: SasSession) -> str
pub fn calculate_mac(shared_secret: [u8; 32], info: str, input: str) -> str
pub fn commitment(pub_b64: str, start_content_canonical_json: str) -> str
pub fn derive_decimals(shared_secret: [u8; 32], info: str) -> (u16, u16, u16)
pub fn derive_emoji(shared_secret: [u8; 32], info: str) -> Vec<SasEmojiPair>
```

### ssss.blood

```blood
pub struct EncryptedAttachment {
    pub ciphertext: Vec<u8>
    pub key_b64url: str
    pub iv_b64: str
    pub sha256_b64: str
}
impl std.Json for plasma.crypto.SsssSecret
pub struct SsssSecret { pub iv: str, pub ciphertext: str, pub mac: str }
pub fn decode_recovery_key(encoded: str) -> [u8; 32] fails { OlmError }
pub fn decrypt_attachment(ciphertext: [u8], key_b64url: str, iv_b64: str, sha256_b64: str) -> Vec<u8> fails { OlmError }
pub fn decrypt_secret(key: [u8; 32], secret_name: str, secret: SsssSecret) -> Vec<u8> fails { OlmError }
pub fn derive_key_from_passphrase(passphrase: str, salt: str, iterations: u32) -> [u8; 32] fails { OlmError }
pub fn encode_recovery_key(key: [u8; 32]) -> str
pub fn encrypt_attachment(plain: [u8], key: [u8; 32], iv: [u8; 16]) -> EncryptedAttachment
pub fn encrypt_secret(key: [u8; 32], secret_name: str, plaintext: [u8], iv: [u8; 16]) -> SsssSecret
```
