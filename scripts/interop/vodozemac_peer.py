#!/usr/bin/env python3
# /// script
# requires-python = ">=3.12"
# dependencies = [
#   "vodozemac",
#   "requests",
#   "cryptography",
# ]
# ///
"""Independent Element Rust `vodozemac` Matrix E2EE interoperability peer.

Tested with Python 3.14.10 and uv 0.13.12 via:
    uv run --with vodozemac --with requests --with cryptography python3 scripts/interop/vodozemac_peer.py ...
(If an environment lacks a Python 3.14 wheel for vodozemac, pass `--python 3.12` to `uv run`.)

Commands:
    setup             Log in to Synapse, upload signed device keys + 20 signed OTKs, persist state.
    verify-and-reply  Accept Plasma's invite, decrypt Olm + Megolm + v2 attachment (+ optional backup),
                      verify Plasma's device_keys & claimed OTK signatures, and reply with vodozemac
                      Olm + Megolm text + v2 encrypted attachment.
    self-test         Run local offline verification of all crypto & HTTP setup flows.
"""

from __future__ import annotations

import argparse
import base64
import hashlib
import hmac
import json
import os
import sys
import tempfile
import threading
import time
import urllib.parse
import uuid
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from typing import Any

import requests
import vodozemac
from cryptography.hazmat.primitives import hashes, padding as sym_padding
from cryptography.hazmat.primitives.asymmetric.x25519 import (
    X25519PrivateKey,
    X25519PublicKey,
)
from cryptography.hazmat.primitives.ciphers import Cipher, algorithms, modes
from cryptography.hazmat.primitives.kdf.hkdf import HKDF

OLM_ALGO = "m.olm.v1.curve25519-aes-sha2"
MEGOLM_ALGO = "m.megolm.v1.aes-sha2"
BASE58_ALPHABET = "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
BASE58_INDEX = {ch: idx for idx, ch in enumerate(BASE58_ALPHABET)}


def log(msg: str) -> None:
    print(f"[vodozemac] {msg}", flush=True)


def canonical_json(obj: Any) -> str:
    """Matrix Canonical JSON: sorted by Unicode code point, no whitespace, unescaped UTF-8."""
    return json.dumps(obj, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def b64_encode_unpadded(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii").rstrip("=")


def b64_decode(text: str) -> bytes:
    cleaned = text.rstrip("=")
    pad = "=" * (-len(cleaned) % 4)
    return base64.b64decode(cleaned + pad)


def b64url_encode_unpadded(data: bytes) -> str:
    return base64.urlsafe_b64encode(data).decode("ascii").rstrip("=")


def b64url_decode(text: str) -> bytes:
    cleaned = text.rstrip("=")
    pad = "=" * (-len(cleaned) % 4)
    return base64.urlsafe_b64decode(cleaned + pad)


def sign_json_object(
    account: vodozemac.Account,
    obj: dict[str, Any],
    user_id: str,
    device_id: str,
) -> dict[str, Any]:
    """Attach Matrix Ed25519 signature over canonical JSON (excluding `signatures` and `unsigned`)."""
    to_sign = {k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}
    payload = canonical_json(to_sign).encode("utf-8")
    sig_b64 = account.sign(payload).to_base64()
    signed = dict(obj)
    sigs = dict(signed.get("signatures", {}))
    user_sigs = dict(sigs.get(user_id, {}))
    user_sigs[f"ed25519:{device_id}"] = sig_b64
    sigs[user_id] = user_sigs
    signed["signatures"] = sigs
    return signed


def verify_json_signature(
    obj: dict[str, Any],
    user_id: str,
    key_id: str,
    ed25519_b64: str,
) -> None:
    """Verify Matrix Ed25519 signature using vodozemac.Ed25519PublicKey.verify_signature."""
    sigs = obj.get("signatures")
    if not isinstance(sigs, dict):
        raise ValueError("Missing 'signatures' object")
    user_sigs = sigs.get(user_id)
    if not isinstance(user_sigs, dict) or key_id not in user_sigs:
        raise ValueError(f"Missing signature for {user_id} / {key_id}")
    sig_b64 = user_sigs[key_id]
    to_verify = {k: v for k, v in obj.items() if k not in ("signatures", "unsigned")}
    payload = canonical_json(to_verify).encode("utf-8")
    pub = vodozemac.Ed25519PublicKey.from_base64(ed25519_b64)
    sig = vodozemac.Ed25519Signature.from_base64(sig_b64)
    pub.verify_signature(payload, sig)


def encode_recovery_key(key_bytes: bytes) -> str:
    """Encode a 32-byte Matrix recovery key as spaced Base58 with 0x8b, 0x01 prefix and XOR parity."""
    if len(key_bytes) != 32:
        raise ValueError(f"Recovery key must be 32 bytes, got {len(key_bytes)}")
    raw = bytearray(35)
    raw[0] = 0x8B
    raw[1] = 0x01
    raw[2:34] = key_bytes
    parity = 0
    for b in raw[:34]:
        parity ^= b
    raw[34] = parity
    num = int.from_bytes(raw, "big")
    digits = []
    for _ in range(48):
        num, rem = divmod(num, 58)
        digits.append(BASE58_ALPHABET[rem])
    if num != 0:
        raise ValueError("Recovery key overflow during Base58 encoding")
    encoded = "".join(reversed(digits))
    return " ".join(encoded[i : i + 4] for i in range(0, 48, 4))


def decode_recovery_key(encoded: str) -> bytes:
    """Decode a Matrix Base58 recovery key, checking 0x8b 0x01 header and XOR parity."""
    cleaned = "".join(ch for ch in encoded if not ch.isspace())
    if len(cleaned) != 48:
        raise ValueError(f"Expected 48 Base58 chars in recovery key, got {len(cleaned)}")
    num = 0
    for ch in cleaned:
        if ch not in BASE58_INDEX:
            raise ValueError(f"Invalid Base58 character in recovery key: {ch!r}")
        num = num * 58 + BASE58_INDEX[ch]
    try:
        raw = num.to_bytes(35, "big")
    except OverflowError as exc:
        raise ValueError("Recovery key integer overflow") from exc
    parity = 0
    for b in raw:
        parity ^= b
    if raw[0] != 0x8B or raw[1] != 0x01 or parity != 0:
        raise ValueError(
            f"Invalid recovery key header/parity: prefix=({raw[0]:#x},{raw[1]:#x}) parity={parity:#x}"
        )
    return bytes(raw[2:34])


def encrypt_backup_blob(
    backup_pub_bytes: bytes,
    plaintext_bytes: bytes,
    ephemeral_priv: X25519PrivateKey | None = None,
) -> dict[str, str]:
    """Encrypt a backup session under m.megolm_backup.v1.curve25519-aes-sha2 (spec MAC over ciphertext)."""
    eph_priv = ephemeral_priv or X25519PrivateKey.generate()
    eph_pub_bytes = eph_priv.public_key().public_bytes_raw()
    shared = eph_priv.exchange(X25519PublicKey.from_public_bytes(backup_pub_bytes))
    hkdf_out = HKDF(
        algorithm=hashes.SHA256(),
        length=80,
        salt=b"\x00" * 32,
        info=b"",
    ).derive(shared)
    aes_key, mac_key, iv = hkdf_out[:32], hkdf_out[32:64], hkdf_out[64:80]
    padder = sym_padding.PKCS7(128).padder()
    padded = padder.update(plaintext_bytes) + padder.finalize()
    enc = Cipher(algorithms.AES(aes_key), modes.CBC(iv)).encryptor()
    ciphertext = enc.update(padded) + enc.finalize()
    mac = hmac.new(mac_key, ciphertext, hashlib.sha256).digest()[:8]
    return {
        "ephemeral": b64_encode_unpadded(eph_pub_bytes),
        "ciphertext": b64_encode_unpadded(ciphertext),
        "mac": b64_encode_unpadded(mac),
    }


def decrypt_backup_blob(
    recovery_key: str,
    ephemeral_b64: str,
    ciphertext_b64: str,
    mac_b64: str,
) -> bytes:
    """Independently decrypt m.megolm_backup.v1.curve25519-aes-sha2 using X25519+HKDF+AES-CBC+HMAC-SHA256."""
    secret_bytes = decode_recovery_key(recovery_key)
    eph_pub_bytes = b64_decode(ephemeral_b64)
    if len(eph_pub_bytes) != 32:
        raise ValueError(f"Expected 32-byte ephemeral key, got {len(eph_pub_bytes)}")
    ciphertext = b64_decode(ciphertext_b64)
    mac = b64_decode(mac_b64)
    if len(mac) != 8:
        raise ValueError(f"Expected 8-byte truncated MAC, got {len(mac)}")

    priv_key = X25519PrivateKey.from_private_bytes(secret_bytes)
    shared = priv_key.exchange(X25519PublicKey.from_public_bytes(eph_pub_bytes))
    hkdf_out = HKDF(
        algorithm=hashes.SHA256(),
        length=80,
        salt=b"\x00" * 32,
        info=b"",
    ).derive(shared)
    aes_key, mac_key, iv = hkdf_out[:32], hkdf_out[32:64], hkdf_out[64:80]

    expected_mac = hmac.new(mac_key, ciphertext, hashlib.sha256).digest()[:8]
    if not hmac.compare_digest(expected_mac, mac):
        raise ValueError("Backup blob HMAC-SHA256 verification failed")

    dec = Cipher(algorithms.AES(aes_key), modes.CBC(iv)).decryptor()
    padded = dec.update(ciphertext) + dec.finalize()
    unpadder = sym_padding.PKCS7(128).unpadder()
    return unpadder.update(padded) + unpadder.finalize()


def verify_backup_file(backup_path: Path) -> str:
    """Read backup JSON written by Plasma, decrypt independently, and verify expected_session_id."""
    data = json.loads(backup_path.read_text(encoding="utf-8"))
    for field in ("recovery_key", "ephemeral", "ciphertext", "mac", "expected_session_id"):
        if field not in data or not isinstance(data[field], str):
            raise ValueError(f"Backup file missing string field '{field}'")

    plaintext_bytes = decrypt_backup_blob(
        recovery_key=data["recovery_key"],
        ephemeral_b64=data["ephemeral"],
        ciphertext_b64=data["ciphertext"],
        mac_b64=data["mac"],
    )
    plaintext_str = plaintext_bytes.decode("utf-8")
    expected_sid = data["expected_session_id"]

    matched = False
    try:
        parsed = json.loads(plaintext_str)
    except json.JSONDecodeError:
        parsed = None

    if isinstance(parsed, dict):
        if parsed.get("session_id") == expected_sid:
            matched = True
        elif isinstance(parsed.get("session_key"), str):
            skey_str = parsed["session_key"]
            for loader in (
                lambda s: vodozemac.InboundGroupSession.import_session(
                    vodozemac.ExportedSessionKey(s)
                ),
                lambda s: vodozemac.InboundGroupSession(vodozemac.SessionKey(s)),
            ):
                try:
                    igs = loader(skey_str)
                    if igs.session_id == expected_sid:
                        matched = True
                        break
                except Exception:
                    continue
    if not matched and expected_sid in plaintext_str:
        matched = True

    if not matched:
        raise ValueError(
            f"Decrypted backup payload did not match expected_session_id={expected_sid!r}: {plaintext_str!r}"
        )
    return plaintext_str


def encrypt_v2_attachment_bytes(plaintext: bytes) -> tuple[bytes, dict[str, Any]]:
    """Encrypt attachment bytes per Matrix v2 EncryptedFile (AES-256-CTR + SHA-256)."""
    key = os.urandom(32)
    # Matrix v2 spec: 64-bit random nonce followed by 64 zero counter bits.
    iv = os.urandom(8) + b"\x00" * 8
    enc = Cipher(algorithms.AES(key), modes.CTR(iv)).encryptor()
    ciphertext = enc.update(plaintext) + enc.finalize()
    sha256_b64 = b64_encode_unpadded(hashlib.sha256(ciphertext).digest())
    file_meta = {
        "v": "v2",
        "key": {
            "kty": "oct",
            "key_ops": ["encrypt", "decrypt"],
            "alg": "A256CTR",
            "k": b64url_encode_unpadded(key),
            "ext": True,
        },
        "iv": b64_encode_unpadded(iv),
        "hashes": {
            "sha256": sha256_b64,
        },
    }
    return ciphertext, file_meta


def decrypt_v2_attachment_bytes(ciphertext: bytes, file_obj: dict[str, Any]) -> bytes:
    """Verify SHA-256 and decrypt Matrix v2 EncryptedFile bytes via AES-256-CTR."""
    if file_obj.get("v") != "v2":
        raise ValueError(f"Unsupported encrypted attachment version: {file_obj.get('v')!r}")
    hashes_obj = file_obj.get("hashes")
    if not isinstance(hashes_obj, dict) or "sha256" not in hashes_obj:
        raise ValueError("Encrypted attachment missing hashes.sha256")
    expected_sha256 = b64_decode(hashes_obj["sha256"])
    actual_sha256 = hashlib.sha256(ciphertext).digest()
    if not hmac.compare_digest(actual_sha256, expected_sha256):
        raise ValueError("Encrypted attachment SHA-256 digest mismatch")

    key_obj = file_obj.get("key")
    if not isinstance(key_obj, dict) or "k" not in key_obj:
        raise ValueError("Encrypted attachment missing key.k")
    key_bytes = b64url_decode(key_obj["k"])
    iv_bytes = b64_decode(file_obj["iv"])
    if len(key_bytes) != 32:
        raise ValueError(f"Expected 32-byte attachment key, got {len(key_bytes)}")
    if len(iv_bytes) != 16:
        raise ValueError(f"Expected 16-byte attachment IV, got {len(iv_bytes)}")

    dec = Cipher(algorithms.AES(key_bytes), modes.CTR(iv_bytes)).decryptor()
    return dec.update(ciphertext) + dec.finalize()


def parse_mxc_uri(mxc_uri: str) -> tuple[str, str]:
    if not mxc_uri.startswith("mxc://"):
        raise ValueError(f"Invalid MXC URI: {mxc_uri!r}")
    rest = mxc_uri[len("mxc://") :]
    parts = rest.split("/", 1)
    if len(parts) != 2 or not parts[0] or not parts[1]:
        raise ValueError(f"Malformed MXC URI: {mxc_uri!r}")
    return parts[0], parts[1]


class MatrixHttp:
    def __init__(self, homeserver: str, access_token: str | None = None) -> None:
        self.homeserver = homeserver.rstrip("/")
        self.access_token = access_token
        self.session = requests.Session()

    def _headers(self, content_type: str | None = "application/json") -> dict[str, str]:
        headers: dict[str, str] = {}
        if self.access_token:
            headers["Authorization"] = f"Bearer {self.access_token}"
        if content_type:
            headers["Content-Type"] = content_type
        return headers

    def request_json(
        self,
        method: str,
        path: str,
        *,
        params: dict[str, Any] | None = None,
        json_body: Any | None = None,
        timeout: float = 20.0,
    ) -> dict[str, Any]:
        url = f"{self.homeserver}{path}"
        resp = self.session.request(
            method,
            url,
            params=params,
            json=json_body,
            headers=self._headers("application/json" if json_body is not None else None),
            timeout=timeout,
        )
        if resp.status_code != 200:
            raise RuntimeError(
                f"HTTP {resp.status_code} on {method} {path}: {resp.text[:500]}"
            )
        return resp.json()

    def download_mxc(self, mxc_uri: str, timeout: float = 20.0) -> bytes:
        server, media_id = parse_mxc_uri(mxc_uri)
        path = (
            "/_matrix/client/v1/media/download/"
            f"{urllib.parse.quote(server, safe='')}/{urllib.parse.quote(media_id, safe='')}"
        )
        url = f"{self.homeserver}{path}"
        resp = self.session.get(url, headers=self._headers(None), timeout=timeout)
        if resp.status_code != 200:
            raise RuntimeError(
                f"HTTP {resp.status_code} downloading media {mxc_uri}: {resp.text[:500]}"
            )
        return resp.content

    def upload_media(
        self,
        data: bytes,
        filename: str,
        content_type: str = "application/octet-stream",
        timeout: float = 20.0,
    ) -> str:
        url = f"{self.homeserver}/_matrix/media/v3/upload"
        resp = self.session.post(
            url,
            params={"filename": filename},
            data=data,
            headers=self._headers(content_type),
            timeout=timeout,
        )
        if resp.status_code != 200:
            raise RuntimeError(
                f"HTTP {resp.status_code} uploading media {filename}: {resp.text[:500]}"
            )
        body = resp.json()
        mxc_uri = body.get("content_uri")
        if not isinstance(mxc_uri, str) or not mxc_uri.startswith("mxc://"):
            raise RuntimeError(f"Unexpected upload response: {body!r}")
        return mxc_uri


def write_json_atomic(path: Path, data: Any) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp_path = path.with_name(f".{path.name}.{os.getpid()}.tmp")
    tmp_path.write_text(json.dumps(data, indent=2, sort_keys=True), encoding="utf-8")
    os.replace(tmp_path, path)


def cmd_setup(args: argparse.Namespace) -> int:
    client = MatrixHttp(args.homeserver)
    log(f"logging in as {args.user!r} on {args.homeserver}")
    login_resp = client.request_json(
        "POST",
        "/_matrix/client/v3/login",
        json_body={
            "type": "m.login.password",
            "identifier": {"type": "m.id.user", "user": args.user},
            "password": args.password,
            "initial_device_display_name": args.device_name,
        },
    )
    user_id = login_resp["user_id"]
    device_id = login_resp["device_id"]
    access_token = login_resp["access_token"]
    client.access_token = access_token
    log(f"logged in: user_id={user_id} device_id={device_id}")

    account = vodozemac.Account()
    account.generate_one_time_keys(20)
    curve25519_b64 = account.curve25519_key.to_base64()
    ed25519_b64 = account.ed25519_key.to_base64()

    device_keys = sign_json_object(
        account,
        {
            "user_id": user_id,
            "device_id": device_id,
            "algorithms": [OLM_ALGO, MEGOLM_ALGO],
            "keys": {
                f"curve25519:{device_id}": curve25519_b64,
                f"ed25519:{device_id}": ed25519_b64,
            },
        },
        user_id,
        device_id,
    )

    one_time_keys: dict[str, Any] = {}
    for key_id, pub_key in account.one_time_keys.items():
        one_time_keys[f"signed_curve25519:{key_id}"] = sign_json_object(
            account,
            {"key": pub_key.to_base64()},
            user_id,
            device_id,
        )

    log(f"uploading device_keys + {len(one_time_keys)} signed_curve25519 OTKs")
    upload_resp = client.request_json(
        "POST",
        "/_matrix/client/v3/keys/upload",
        json_body={
            "device_keys": device_keys,
            "one_time_keys": one_time_keys,
        },
    )
    counts = upload_resp.get("one_time_key_counts", {})
    log(f"keys/upload HTTP 200 ok: one_time_key_counts={counts}")
    if counts.get("signed_curve25519", 0) < 20:
        raise RuntimeError(f"Expected >= 20 uploaded signed_curve25519 OTKs, got {counts}")

    account.mark_keys_as_published()
    pickle_key = os.urandom(32)
    pickle_str = account.pickle(pickle_key)

    state = {
        "homeserver": args.homeserver.rstrip("/"),
        "user_id": user_id,
        "device_id": device_id,
        "curve25519": curve25519_b64,
        "ed25519": ed25519_b64,
        "access_token": access_token,
        "pickle": pickle_str,
        "pickle_key_hex": pickle_key.hex(),
    }
    write_json_atomic(Path(args.state_file), state)
    log(
        f"setup complete: state={args.state_file} curve25519={curve25519_b64} ed25519={ed25519_b64}"
    )
    return 0


def cmd_verify_and_reply(args: argparse.Namespace) -> int:
    state = json.loads(Path(args.state_file).read_text(encoding="utf-8"))
    homeserver: str = state["homeserver"]
    my_user_id: str = state["user_id"]
    my_device_id: str = state["device_id"]
    my_curve25519: str = state["curve25519"]
    my_ed25519: str = state["ed25519"]
    pickle_key = bytes.fromhex(state["pickle_key_hex"])
    account = vodozemac.Account.from_pickle(state["pickle"], pickle_key)

    assert account.curve25519_key.to_base64() == my_curve25519
    assert account.ed25519_key.to_base64() == my_ed25519
    log(f"restored vodozemac.Account for {my_user_id} / {my_device_id}")

    client = MatrixHttp(homeserver, state["access_token"])
    expected_sender: str = args.expected_sender
    expected_text: str = args.expected_text
    expected_att_text: str = args.expected_attachment_text

    next_batch: str | None = None
    joined_room_id: str | None = None
    olm_sessions: dict[str, list[vodozemac.Session]] = {}
    inbound_group_sessions: dict[tuple[str, str, str], vodozemac.InboundGroupSession] = {}
    pending_events: list[tuple[str, dict[str, Any]]] = []
    processed_event_ids: set[str] = set()

    decrypted_text: str | None = None
    decrypted_attachment: str | None = None
    peer_device_id: str | None = None
    peer_curve25519: str | None = None

    deadline = time.monotonic() + float(args.timeout)
    log(
        f"waiting up to {args.timeout}s for invite, Olm m.room_key, Megolm text & v2 attachment from {expected_sender}"
    )

    while time.monotonic() < deadline:
        remaining_ms = max(250, min(1500, int((deadline - time.monotonic()) * 1000)))
        params: dict[str, Any] = {"timeout": remaining_ms}
        if next_batch is not None:
            params["since"] = next_batch

        sync_resp = client.request_json(
            "GET",
            "/_matrix/client/v3/sync",
            params=params,
            timeout=(remaining_ms / 1000.0) + 15.0,
        )
        next_batch = sync_resp.get("next_batch", next_batch)

        # 1. Accept invites from expected_sender
        invites = sync_resp.get("rooms", {}).get("invite", {})
        for room_id, invite_data in invites.items():
            invite_events = invite_data.get("invite_state", {}).get("events", [])
            from_expected = any(ev.get("sender") == expected_sender for ev in invite_events)
            if from_expected or not invite_events:
                log(f"accepting invite to {room_id} from {expected_sender}")
                client.request_json(
                    "POST",
                    f"/_matrix/client/v3/join/{urllib.parse.quote(room_id, safe='')}",
                    json_body={},
                )
                joined_room_id = room_id
                log(f"joined encrypted room {room_id}")

        # 2. Process to_device m.room.encrypted (Olm PreKey / normal m.room_key)
        to_device_events = sync_resp.get("to_device", {}).get("events", [])
        for td in to_device_events:
            if td.get("type") != "m.room.encrypted" or td.get("sender") != expected_sender:
                continue
            content = td.get("content", {})
            if content.get("algorithm") != OLM_ALGO:
                continue
            sender_key = content.get("sender_key")
            ct_map = content.get("ciphertext", {})
            my_ct = ct_map.get(my_curve25519)
            if not isinstance(sender_key, str) or not isinstance(my_ct, dict):
                continue

            msg_type = my_ct.get("type")
            body_b64 = my_ct.get("body")
            if msg_type not in (0, 1) or not isinstance(body_b64, str):
                continue
            body_bytes = b64_decode(body_b64)
            any_msg = vodozemac.AnyOlmMessage.from_parts(msg_type, body_bytes)

            plaintext_bytes: bytes | None = None
            for existing_sess in olm_sessions.get(sender_key, []):
                try:
                    plaintext_bytes = existing_sess.decrypt(any_msg)
                    break
                except Exception:
                    continue

            if plaintext_bytes is None and msg_type == 0:
                prekey = vodozemac.PreKeyMessage.from_base64(body_b64)
                sender_pub = vodozemac.Curve25519PublicKey.from_base64(sender_key)
                sess, plaintext_bytes = account.create_inbound_session(sender_pub, prekey)
                olm_sessions.setdefault(sender_key, []).append(sess)
                log(
                    f"created inbound vodozemac Olm session ({sess.session_id}) from Plasma sender_key={sender_key}"
                )

            if plaintext_bytes is None:
                raise RuntimeError(
                    f"Failed to decrypt Olm to_device message (type={msg_type}) from {expected_sender}"
                )

            payload = json.loads(plaintext_bytes.decode("utf-8"))
            if payload.get("sender") != expected_sender:
                raise RuntimeError(f"Olm payload sender mismatch: {payload.get('sender')!r}")
            if payload.get("recipient") != my_user_id:
                raise RuntimeError(f"Olm payload recipient mismatch: {payload.get('recipient')!r}")
            if payload.get("recipient_keys", {}).get("ed25519") != my_ed25519:
                raise RuntimeError("Olm payload recipient_keys.ed25519 mismatch")

            if payload.get("type") == "m.room_key":
                rk = payload.get("content", {})
                if rk.get("algorithm") != MEGOLM_ALGO:
                    continue
                rk_room = rk["room_id"]
                rk_sid = rk["session_id"]
                rk_skey = rk["session_key"]
                igs = vodozemac.InboundGroupSession(vodozemac.SessionKey(rk_skey))
                if igs.session_id != rk_sid:
                    raise RuntimeError(
                        f"InboundGroupSession session_id mismatch: {igs.session_id} != {rk_sid}"
                    )
                inbound_group_sessions[(rk_room, sender_key, rk_sid)] = igs
                peer_curve25519 = sender_key
                if isinstance(payload.get("sender_device"), str):
                    peer_device_id = payload["sender_device"]
                log(
                    f"imported Plasma Megolm room key: room={rk_room} session_id={rk_sid} sender_device={peer_device_id}"
                )

        # 3. Collect encrypted timeline events
        joined_rooms = sync_resp.get("rooms", {}).get("join", {})
        for room_id, rdata in joined_rooms.items():
            if joined_room_id is None:
                joined_room_id = room_id
            for ev in rdata.get("timeline", {}).get("events", []):
                ev_id = ev.get("event_id")
                if not ev_id or ev_id in processed_event_ids:
                    continue
                if ev.get("type") == "m.room.encrypted" and ev.get("sender") == expected_sender:
                    pending_events.append((room_id, ev))

        # 4. Attempt decryption of pending encrypted timeline events
        still_pending: list[tuple[str, dict[str, Any]]] = []
        for room_id, ev in pending_events:
            ev_id = ev["event_id"]
            if ev_id in processed_event_ids:
                continue
            content = ev.get("content", {})
            if content.get("algorithm") != MEGOLM_ALGO:
                continue
            s_key = content.get("sender_key")
            sid = content.get("session_id")
            ct = content.get("ciphertext")
            igs = inbound_group_sessions.get((room_id, s_key, sid))
            if igs is None:
                still_pending.append((room_id, ev))
                continue

            dec = igs.decrypt(vodozemac.MegolmMessage.from_base64(ct))
            inner = json.loads(dec.plaintext.decode("utf-8"))
            if inner.get("room_id") != room_id:
                raise RuntimeError(
                    f"Decrypted Megolm room_id mismatch: {inner.get('room_id')} != {room_id}"
                )
            processed_event_ids.add(ev_id)
            joined_room_id = room_id
            if peer_device_id is None and isinstance(content.get("device_id"), str):
                peer_device_id = content["device_id"]
            if peer_curve25519 is None and isinstance(s_key, str):
                peer_curve25519 = s_key

            if inner.get("type") != "m.room.message":
                continue
            inner_content = inner.get("content", {})
            msgtype = inner_content.get("msgtype")
            if msgtype == "m.text":
                body = inner_content.get("body")
                log(
                    f"decrypted Megolm m.text (event={ev_id}, index={dec.message_index}): {body!r}"
                )
                if body == expected_text:
                    decrypted_text = body
                else:
                    log(
                        f"note: m.text body did not match expected_text ({expected_text!r}); continuing"
                    )
            elif msgtype in ("m.file", "m.image", "m.audio", "m.video") and isinstance(
                inner_content.get("file"), dict
            ):
                file_obj = inner_content["file"]
                mxc_url = file_obj.get("url")
                if not isinstance(mxc_url, str):
                    raise RuntimeError(f"Encrypted attachment missing file.url: {file_obj!r}")
                log(f"downloading encrypted Matrix v2 attachment from {mxc_url}")
                enc_bytes = client.download_mxc(mxc_url)
                plain_att_bytes = decrypt_v2_attachment_bytes(enc_bytes, file_obj)
                att_str = plain_att_bytes.decode("utf-8")
                log(
                    f"verified SHA-256 & decrypted Matrix v2 attachment ({len(plain_att_bytes)} bytes): {att_str!r}"
                )
                if att_str == expected_att_text:
                    decrypted_attachment = att_str
                else:
                    raise RuntimeError(
                        f"Decrypted attachment text mismatch: got {att_str!r}, expected {expected_att_text!r}"
                    )
        pending_events = still_pending

        if decrypted_text == expected_text and decrypted_attachment == expected_att_text:
            break

    if decrypted_text != expected_text:
        raise RuntimeError(
            f"Timed out waiting for expected Megolm text {expected_text!r} (got {decrypted_text!r})"
        )
    if decrypted_attachment != expected_att_text:
        raise RuntimeError(
            f"Timed out waiting for expected encrypted v2 attachment {expected_att_text!r} "
            f"(got {decrypted_attachment!r})"
        )
    if joined_room_id is None:
        raise RuntimeError("No joined room discovered")

    # 5. Optional key backup verification
    backup_verified = False
    if args.backup_file:
        backup_path = Path(args.backup_file)
        # Brief grace wait in case Plasma writes the backup file right after sending the attachment.
        wait_until = time.monotonic() + 3.0
        while time.monotonic() < wait_until:
            if backup_path.exists() and backup_path.stat().st_size > 0:
                break
            time.sleep(0.1)
        if backup_path.exists():
            log(f"verifying Plasma key backup blob at {backup_path}")
            decrypted_backup_str = verify_backup_file(backup_path)
            backup_verified = True
            log(f"verified m.megolm_backup.v1.curve25519-aes-sha2 backup ({len(decrypted_backup_str)} bytes)")
        else:
            log(f"backup file {backup_path} not present (optional); skipping backup check")

    # 6. Query Plasma's device keys & verify Ed25519 signature over device_keys
    log(f"querying Plasma device keys for {expected_sender}")
    query_resp = client.request_json(
        "POST",
        "/_matrix/client/v3/keys/query",
        json_body={"device_keys": {expected_sender: []}},
    )
    user_devices = query_resp.get("device_keys", {}).get(expected_sender, {})
    if not isinstance(user_devices, dict) or not user_devices:
        raise RuntimeError(f"No device_keys returned for {expected_sender}: {query_resp!r}")

    if peer_device_id is None or peer_device_id not in user_devices:
        # Match by curve25519 if known, else pick sole device
        for dev_id, dev_obj in user_devices.items():
            if peer_curve25519 and dev_obj.get("keys", {}).get(f"curve25519:{dev_id}") == peer_curve25519:
                peer_device_id = dev_id
                break
        if peer_device_id is None:
            peer_device_id = next(iter(user_devices.keys()))

    peer_dev_obj = user_devices[peer_device_id]
    peer_keys = peer_dev_obj.get("keys", {})
    queried_curve_b64 = peer_keys[f"curve25519:{peer_device_id}"]
    queried_ed_b64 = peer_keys[f"ed25519:{peer_device_id}"]
    if peer_curve25519 and queried_curve_b64 != peer_curve25519:
        raise RuntimeError(
            f"Plasma curve25519 mismatch between m.room_key ({peer_curve25519}) and keys/query ({queried_curve_b64})"
        )
    verify_json_signature(
        peer_dev_obj,
        expected_sender,
        f"ed25519:{peer_device_id}",
        queried_ed_b64,
    )
    log(f"verified Plasma device_keys Ed25519 signature for {expected_sender}/{peer_device_id}")

    # 7. Claim a Plasma signed_curve25519 OTK & verify Ed25519 signature
    log(f"claiming signed_curve25519 OTK for {expected_sender}/{peer_device_id}")
    claim_resp = client.request_json(
        "POST",
        "/_matrix/client/v3/keys/claim",
        json_body={"one_time_keys": {expected_sender: {peer_device_id: "signed_curve25519"}}},
    )
    claimed_dev = claim_resp.get("one_time_keys", {}).get(expected_sender, {}).get(peer_device_id, {})
    otk_entry = None
    for key_name, key_obj in claimed_dev.items():
        if key_name.startswith("signed_curve25519:") and isinstance(key_obj, dict):
            otk_entry = (key_name, key_obj)
            break
    if otk_entry is None:
        raise RuntimeError(f"No signed_curve25519 OTK claimed for Plasma: {claim_resp!r}")

    otk_name, otk_obj = otk_entry
    verify_json_signature(
        otk_obj,
        expected_sender,
        f"ed25519:{peer_device_id}",
        queried_ed_b64,
    )
    peer_otk_b64 = otk_obj["key"]
    log(f"verified Plasma claimed OTK ({otk_name}) Ed25519 signature")

    # 8. Create outbound vodozemac GroupSession + outbound Olm session, send m.room_key via sendToDevice
    group_session = vodozemac.GroupSession()
    # Capture session_key at message_index 0 BEFORE encrypting any messages!
    group_session_id = group_session.session_id
    group_session_key_b64 = group_session.session_key.to_base64()

    outbound_olm = account.create_outbound_session(
        vodozemac.Curve25519PublicKey.from_base64(queried_curve_b64),
        vodozemac.Curve25519PublicKey.from_base64(peer_otk_b64),
    )
    room_key_payload = {
        "type": "m.room_key",
        "content": {
            "algorithm": MEGOLM_ALGO,
            "room_id": joined_room_id,
            "session_id": group_session_id,
            "session_key": group_session_key_b64,
        },
        "sender": my_user_id,
        "sender_device": my_device_id,
        "recipient": expected_sender,
        "recipient_keys": {"ed25519": queried_ed_b64},
        "keys": {"ed25519": my_ed25519},
    }
    olm_encrypted = outbound_olm.encrypt(json.dumps(room_key_payload).encode("utf-8"))
    olm_msg_type, olm_body_bytes = olm_encrypted.to_parts()
    to_device_content = {
        "algorithm": OLM_ALGO,
        "sender_key": my_curve25519,
        "ciphertext": {
            queried_curve_b64: {
                "type": olm_msg_type,
                "body": b64_encode_unpadded(olm_body_bytes),
            }
        },
    }
    txn_rk = f"vodo-rk-{uuid.uuid4().hex}"
    client.request_json(
        "PUT",
        f"/_matrix/client/v3/sendToDevice/m.room.encrypted/{txn_rk}",
        json_body={"messages": {expected_sender: {peer_device_id: to_device_content}}},
    )
    log(
        f"sent vodozemac m.room_key via Olm (type={olm_msg_type}, session_id={group_session_id}) to {expected_sender}/{peer_device_id}"
    )

    sent_event_ids: list[str] = []

    # 9. Encrypt and send Megolm reply text message
    reply_text_inner = {
        "type": "m.room.message",
        "room_id": joined_room_id,
        "content": {
            "msgtype": "m.text",
            "body": args.reply_text,
        },
    }
    reply_text_ct = group_session.encrypt(
        json.dumps(reply_text_inner).encode("utf-8")
    ).to_base64()
    txn_txt = f"vodo-txt-{uuid.uuid4().hex}"
    txt_resp = client.request_json(
        "PUT",
        f"/_matrix/client/v3/rooms/{urllib.parse.quote(joined_room_id, safe='')}/send/m.room.encrypted/{txn_txt}",
        json_body={
            "algorithm": MEGOLM_ALGO,
            "sender_key": my_curve25519,
            "ciphertext": reply_text_ct,
            "session_id": group_session_id,
            "device_id": my_device_id,
        },
    )
    sent_event_ids.append(txt_resp["event_id"])
    log(f"sent Megolm reply text event {txt_resp['event_id']}: {args.reply_text!r}")

    # 10. Encrypt Matrix v2 attachment, upload media, and send Megolm m.file event
    reply_att_bytes = args.reply_attachment_text.encode("utf-8")
    enc_att_bytes, file_meta = encrypt_v2_attachment_bytes(reply_att_bytes)
    reply_mxc = client.upload_media(
        enc_att_bytes,
        filename="vodozemac-reply.txt",
        content_type="application/octet-stream",
    )
    file_meta["url"] = reply_mxc
    reply_file_inner = {
        "type": "m.room.message",
        "room_id": joined_room_id,
        "content": {
            "msgtype": "m.file",
            "body": "vodozemac-reply.txt",
            "filename": "vodozemac-reply.txt",
            "info": {
                "mimetype": "text/plain",
                "size": len(reply_att_bytes),
            },
            "file": file_meta,
        },
    }
    reply_file_ct = group_session.encrypt(
        json.dumps(reply_file_inner).encode("utf-8")
    ).to_base64()
    txn_att = f"vodo-att-{uuid.uuid4().hex}"
    att_resp = client.request_json(
        "PUT",
        f"/_matrix/client/v3/rooms/{urllib.parse.quote(joined_room_id, safe='')}/send/m.room.encrypted/{txn_att}",
        json_body={
            "algorithm": MEGOLM_ALGO,
            "sender_key": my_curve25519,
            "ciphertext": reply_file_ct,
            "session_id": group_session_id,
            "device_id": my_device_id,
        },
    )
    sent_event_ids.append(att_resp["event_id"])
    log(
        f"sent Megolm v2 encrypted attachment event {att_resp['event_id']} (mxc={reply_mxc}, {len(reply_att_bytes)} bytes)"
    )

    result = {
        "ok": True,
        "room_id": joined_room_id,
        "peer_user_id": expected_sender,
        "peer_device_id": peer_device_id,
        "decrypted_text": decrypted_text,
        "decrypted_attachment": decrypted_attachment,
        "backup_verified": backup_verified,
        "sent_event_ids": sent_event_ids,
    }
    write_json_atomic(Path(args.result_file), result)
    log(f"wrote result summary to {args.result_file}; verify-and-reply PASSED")
    return 0


def cmd_self_test(_args: argparse.Namespace) -> int:
    """Offline self-test covering vodozemac Olm/Megolm, canonical JSON, v2 attachment, backup & setup HTTP."""
    log("running offline self-test")

    # 1. Canonical JSON Unicode code-point sorting + Ed25519 sign/verify + tamper detection
    acc_a = vodozemac.Account()
    acc_b = vodozemac.Account()
    sample_obj = {
        "z": 1,
        "a": "hello 🚀",
        "unsigned": {"ignored": True},
        "B": [3, 2, 1],
    }
    signed = sign_json_object(acc_a, sample_obj, "@alice:localhost", "DEV_A")
    verify_json_signature(signed, "@alice:localhost", "ed25519:DEV_A", acc_a.ed25519_key.to_base64())
    tampered = dict(signed, z=2)
    try:
        verify_json_signature(
            tampered, "@alice:localhost", "ed25519:DEV_A", acc_a.ed25519_key.to_base64()
        )
        raise AssertionError("Tampered JSON signature unexpectedly verified")
    except vodozemac.SignatureException:
        pass
    log("self-test 1/6: canonical JSON + Ed25519 sign/verify ok")

    # 2. Account pickle / unpickle roundtrip
    pk = os.urandom(32)
    restored = vodozemac.Account.from_pickle(acc_a.pickle(pk), pk)
    assert restored.curve25519_key.to_base64() == acc_a.curve25519_key.to_base64()
    assert restored.ed25519_key.to_base64() == acc_a.ed25519_key.to_base64()
    log("self-test 2/6: Account pickle/unpickle ok")

    # 3. Bidirectional Olm PreKey + normal message roundtrip (with base64 wire encoding)
    acc_b.generate_one_time_keys(5)
    _, otk_b = next(iter(acc_b.one_time_keys.items()))
    sess_a = acc_a.create_outbound_session(acc_b.curve25519_key, otk_b)
    m0 = sess_a.encrypt(b"prekey room_key payload")
    t0, b0 = m0.to_parts()
    assert t0 == 0
    b0_b64 = b64_encode_unpadded(b0)
    sess_b, pt0 = acc_b.create_inbound_session(
        acc_a.curve25519_key, vodozemac.PreKeyMessage.from_base64(b0_b64)
    )
    assert pt0 == b"prekey room_key payload"
    m1 = sess_b.encrypt(b"normal reply payload")
    t1, b1 = m1.to_parts()
    assert t1 == 1
    pt1 = sess_a.decrypt(vodozemac.AnyOlmMessage.from_parts(t1, b64_decode(b64_encode_unpadded(b1))))
    assert pt1 == b"normal reply payload"
    log("self-test 3/6: Olm PreKey + normal bidirectional roundtrip ok")

    # 4. Megolm GroupSession -> SessionKey -> InboundGroupSession + ExportedSessionKey
    gs = vodozemac.GroupSession()
    skey_b64 = gs.session_key.to_base64()
    m_ct = gs.encrypt(b'{"type":"m.room.message","body":"megolm ok"}').to_base64()
    igs = vodozemac.InboundGroupSession(vodozemac.SessionKey(skey_b64))
    assert igs.session_id == gs.session_id
    dec = igs.decrypt(vodozemac.MegolmMessage.from_base64(m_ct))
    assert dec.plaintext == b'{"type":"m.room.message","body":"megolm ok"}'
    assert dec.message_index == 0
    exp_b64 = igs.export_at(0).to_base64()
    igs_imported = vodozemac.InboundGroupSession.import_session(vodozemac.ExportedSessionKey(exp_b64))
    assert igs_imported.session_id == gs.session_id
    log("self-test 4/6: Megolm GroupSession + InboundGroupSession + ExportedSessionKey ok")

    # 5. Matrix v2 encrypted attachment roundtrip + tamper detection
    att_plain = b"Confidential Plasma <-> vodozemac attachment bytes \x00\xff!"
    att_ct, file_meta = encrypt_v2_attachment_bytes(att_plain)
    assert decrypt_v2_attachment_bytes(att_ct, file_meta) == att_plain
    try:
        decrypt_v2_attachment_bytes(bytes([att_ct[0] ^ 1]) + att_ct[1:], file_meta)
        raise AssertionError("Tampered attachment unexpectedly passed SHA-256")
    except ValueError:
        pass
    log("self-test 5/6: Matrix v2 AES-256-CTR + SHA-256 attachment roundtrip ok")

    # 6. Base58 recovery key + independent m.megolm_backup.v1.curve25519-aes-sha2 + mock HTTP setup
    raw_secret = os.urandom(32)
    rec_key = encode_recovery_key(raw_secret)
    assert decode_recovery_key(rec_key) == raw_secret
    bad_rec = rec_key[:-1] + ("1" if rec_key[-1] != "1" else "2")
    try:
        decode_recovery_key(bad_rec)
        raise AssertionError("Corrupted Base58 recovery key unexpectedly decoded")
    except ValueError:
        pass

    backup_pub = X25519PrivateKey.from_private_bytes(raw_secret).public_key().public_bytes_raw()
    backup_payload = json.dumps({"session_id": gs.session_id, "session_key": exp_b64}).encode("utf-8")
    blob = encrypt_backup_blob(backup_pub, backup_payload)
    with tempfile.TemporaryDirectory(prefix="vodo_selftest_") as tmpdir:
        backup_file = Path(tmpdir) / "backup.json"
        backup_file.write_text(
            json.dumps(
                {
                    "recovery_key": rec_key,
                    "ephemeral": blob["ephemeral"],
                    "ciphertext": blob["ciphertext"],
                    "mac": blob["mac"],
                    "expected_session_id": gs.session_id,
                }
            ),
            encoding="utf-8",
        )
        assert gs.session_id in verify_backup_file(backup_file)

        # Full bidirectional mock Synapse test of `setup` + `verify-and-reply`
        alice_acc = vodozemac.Account()
        alice_acc.generate_one_time_keys(5)
        alice_user = "@plasma_alice:localhost"
        alice_dev = "PLASMA_MOCK_DEV"
        alice_curve = alice_acc.curve25519_key.to_base64()
        alice_ed = alice_acc.ed25519_key.to_base64()
        alice_dk = sign_json_object(
            alice_acc,
            {
                "user_id": alice_user,
                "device_id": alice_dev,
                "algorithms": [OLM_ALGO, MEGOLM_ALGO],
                "keys": {
                    f"curve25519:{alice_dev}": alice_curve,
                    f"ed25519:{alice_dev}": alice_ed,
                },
            },
            alice_user,
            alice_dev,
        )
        alice_otk_id, alice_otk_pub = next(iter(alice_acc.one_time_keys.items()))
        alice_signed_otk = sign_json_object(
            alice_acc,
            {"key": alice_otk_pub.to_base64()},
            alice_user,
            alice_dev,
        )

        room_id = "!mockroom:localhost"
        expected_text = "Hello vodozemac from mock Plasma!"
        expected_att_text = "Mock Plasma v2 attachment bytes!"
        reply_text = "Hello mock Plasma from vodozemac!"
        reply_att_text = "Mock vodozemac v2 reply attachment bytes!"

        captured: dict[str, Any] = {
            "joined": False,
            "sync_count": 0,
            "media": {},
            "to_device_sent": [],
            "room_events_sent": [],
            "alice_prepared": False,
            "alice_to_device": [],
            "alice_timeline": [],
        }

        def prepare_alice_messages(bob_state: dict[str, Any]) -> None:
            if captured["alice_prepared"]:
                return
            bob_dk = captured["upload"]["device_keys"]
            bob_ed = bob_state["ed25519"]
            bob_curve = bob_state["curve25519"]
            verify_json_signature(bob_dk, bob_state["user_id"], f"ed25519:{bob_state['device_id']}", bob_ed)
            bob_otk_obj = next(iter(captured["upload"]["one_time_keys"].values()))
            verify_json_signature(bob_otk_obj, bob_state["user_id"], f"ed25519:{bob_state['device_id']}", bob_ed)

            alice_gs = vodozemac.GroupSession()
            alice_sid = alice_gs.session_id
            alice_skey = alice_gs.session_key.to_base64()

            alice_olm = alice_acc.create_outbound_session(
                vodozemac.Curve25519PublicKey.from_base64(bob_curve),
                vodozemac.Curve25519PublicKey.from_base64(bob_otk_obj["key"]),
            )
            rk_payload = {
                "type": "m.room_key",
                "content": {
                    "algorithm": MEGOLM_ALGO,
                    "room_id": room_id,
                    "session_id": alice_sid,
                    "session_key": alice_skey,
                },
                "sender": alice_user,
                "sender_device": alice_dev,
                "recipient": bob_state["user_id"],
                "recipient_keys": {"ed25519": bob_ed},
                "keys": {"ed25519": alice_ed},
            }
            olm_enc = alice_olm.encrypt(json.dumps(rk_payload).encode("utf-8"))
            mt, mb = olm_enc.to_parts()
            captured["alice_to_device"].append(
                {
                    "type": "m.room.encrypted",
                    "sender": alice_user,
                    "content": {
                        "algorithm": OLM_ALGO,
                        "sender_key": alice_curve,
                        "ciphertext": {bob_curve: {"type": mt, "body": b64_encode_unpadded(mb)}},
                    },
                }
            )

            ct_txt = alice_gs.encrypt(
                json.dumps(
                    {
                        "type": "m.room.message",
                        "room_id": room_id,
                        "content": {"msgtype": "m.text", "body": expected_text},
                    }
                ).encode("utf-8")
            ).to_base64()
            att_ct_bytes, att_file = encrypt_v2_attachment_bytes(expected_att_text.encode("utf-8"))
            captured["media"][("localhost", "plasma_att_1")] = att_ct_bytes
            att_file["url"] = "mxc://localhost/plasma_att_1"
            ct_att = alice_gs.encrypt(
                json.dumps(
                    {
                        "type": "m.room.message",
                        "room_id": room_id,
                        "content": {
                            "msgtype": "m.file",
                            "body": "plasma.txt",
                            "file": att_file,
                        },
                    }
                ).encode("utf-8")
            ).to_base64()

            captured["alice_timeline"].extend(
                [
                    {
                        "event_id": "$ev_txt_1",
                        "type": "m.room.encrypted",
                        "sender": alice_user,
                        "content": {
                            "algorithm": MEGOLM_ALGO,
                            "sender_key": alice_curve,
                            "ciphertext": ct_txt,
                            "session_id": alice_sid,
                            "device_id": alice_dev,
                        },
                    },
                    {
                        "event_id": "$ev_att_1",
                        "type": "m.room.encrypted",
                        "sender": alice_user,
                        "content": {
                            "algorithm": MEGOLM_ALGO,
                            "sender_key": alice_curve,
                            "ciphertext": ct_att,
                            "session_id": alice_sid,
                            "device_id": alice_dev,
                        },
                    },
                ]
            )
            captured["alice_prepared"] = True

        class MockSynapse(BaseHTTPRequestHandler):
            def log_message(self, format: str, *args: Any) -> None:
                return

            def _send_json(self, obj: Any, status: int = 200) -> None:
                encoded = json.dumps(obj).encode("utf-8")
                self.send_response(status)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(encoded)))
                self.end_headers()
                self.wfile.write(encoded)

            def do_GET(self) -> None:
                parsed = urllib.parse.urlsplit(self.path)
                if parsed.path == "/_matrix/client/v3/sync":
                    captured["sync_count"] += 1
                    n = captured["sync_count"]
                    if not captured["joined"]:
                        self._send_json(
                            {
                                "next_batch": f"b{n}",
                                "rooms": {
                                    "invite": {
                                        room_id: {
                                            "invite_state": {
                                                "events": [{"sender": alice_user, "type": "m.room.member"}]
                                            }
                                        }
                                    }
                                },
                            }
                        )
                    else:
                        prepare_alice_messages(captured["bob_state"])
                        td = list(captured["alice_to_device"])
                        captured["alice_to_device"].clear()
                        tl = list(captured["alice_timeline"])
                        captured["alice_timeline"].clear()
                        self._send_json(
                            {
                                "next_batch": f"b{n}",
                                "to_device": {"events": td},
                                "rooms": {"join": {room_id: {"timeline": {"events": tl}}}},
                            }
                        )
                    return
                if parsed.path.startswith("/_matrix/client/v1/media/download/"):
                    parts = parsed.path[len("/_matrix/client/v1/media/download/") :].split("/", 1)
                    key = (urllib.parse.unquote(parts[0]), urllib.parse.unquote(parts[1]))
                    data = captured["media"].get(key)
                    if data is None:
                        self.send_response(404)
                        self.end_headers()
                        return
                    self.send_response(200)
                    self.send_header("Content-Type", "application/octet-stream")
                    self.send_header("Content-Length", str(len(data)))
                    self.end_headers()
                    self.wfile.write(data)
                    return
                self.send_response(404)
                self.end_headers()

            def do_POST(self) -> None:
                parsed = urllib.parse.urlsplit(self.path)
                length = int(self.headers.get("Content-Length", "0"))
                raw_body = self.rfile.read(length)
                if parsed.path == "/_matrix/media/v3/upload":
                    media_id = f"vodo_att_{len(captured['media']) + 1}"
                    captured["media"][("localhost", media_id)] = raw_body
                    self._send_json({"content_uri": f"mxc://localhost/{media_id}"})
                    return
                body = json.loads(raw_body.decode("utf-8")) if raw_body else {}
                if parsed.path == "/_matrix/client/v3/login":
                    captured["login"] = body
                    self._send_json(
                        {
                            "user_id": "@vodo_bob:localhost",
                            "device_id": "VODO_MOCK_DEV",
                            "access_token": "mock_tok_123",
                        }
                    )
                elif parsed.path == "/_matrix/client/v3/keys/upload":
                    captured["upload"] = body
                    self._send_json(
                        {
                            "one_time_key_counts": {
                                "signed_curve25519": len(body.get("one_time_keys", {}))
                            }
                        }
                    )
                elif parsed.path.startswith("/_matrix/client/v3/join/"):
                    captured["joined"] = True
                    self._send_json({"room_id": room_id})
                elif parsed.path == "/_matrix/client/v3/keys/query":
                    self._send_json({"device_keys": {alice_user: {alice_dev: alice_dk}}})
                elif parsed.path == "/_matrix/client/v3/keys/claim":
                    self._send_json(
                        {
                            "one_time_keys": {
                                alice_user: {
                                    alice_dev: {f"signed_curve25519:{alice_otk_id}": alice_signed_otk}
                                }
                            }
                        }
                    )
                else:
                    self.send_response(404)
                    self.end_headers()

            def do_PUT(self) -> None:
                parsed = urllib.parse.urlsplit(self.path)
                length = int(self.headers.get("Content-Length", "0"))
                body = json.loads(self.rfile.read(length).decode("utf-8"))
                if parsed.path.startswith("/_matrix/client/v3/sendToDevice/m.room.encrypted/"):
                    captured["to_device_sent"].append(body)
                    self._send_json({})
                elif "/send/m.room.encrypted/" in parsed.path:
                    ev_id = f"$vodo_ev_{len(captured['room_events_sent']) + 1}"
                    captured["room_events_sent"].append(body)
                    self._send_json({"event_id": ev_id})
                else:
                    self.send_response(404)
                    self.end_headers()

        server = HTTPServer(("127.0.0.1", 0), MockSynapse)
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        try:
            state_file = Path(tmpdir) / "state.json"
            result_file = Path(tmpdir) / "result.json"
            setup_args = argparse.Namespace(
                homeserver=f"http://127.0.0.1:{port}",
                user="vodo_bob",
                password="secret",
                state_file=str(state_file),
                device_name="Vodozemac Self-Test",
            )
            assert cmd_setup(setup_args) == 0
            st = json.loads(state_file.read_text(encoding="utf-8"))
            captured["bob_state"] = st
            assert st["user_id"] == "@vodo_bob:localhost"
            assert st["device_id"] == "VODO_MOCK_DEV"
            assert len(captured["upload"]["one_time_keys"]) == 20

            verify_args = argparse.Namespace(
                state_file=str(state_file),
                expected_sender=alice_user,
                expected_text=expected_text,
                expected_attachment_text=expected_att_text,
                reply_text=reply_text,
                reply_attachment_text=reply_att_text,
                result_file=str(result_file),
                backup_file=str(backup_file),
                timeout=10.0,
            )
            assert cmd_verify_and_reply(verify_args) == 0

            res = json.loads(result_file.read_text(encoding="utf-8"))
            assert res["ok"] is True
            assert res["room_id"] == room_id
            assert res["decrypted_text"] == expected_text
            assert res["decrypted_attachment"] == expected_att_text
            assert res["backup_verified"] is True
            assert len(res["sent_event_ids"]) == 2

            # Verify simulated Alice decrypts vodozemac's Olm m.room_key + Megolm reply + v2 attachment
            td_msg = captured["to_device_sent"][0]["messages"][alice_user][alice_dev]
            bob_olm_ct = td_msg["ciphertext"][alice_curve]
            assert bob_olm_ct["type"] == 0
            _, rk_plain = alice_acc.create_inbound_session(
                vodozemac.Curve25519PublicKey.from_base64(td_msg["sender_key"]),
                vodozemac.PreKeyMessage.from_base64(bob_olm_ct["body"]),
            )
            rk_obj = json.loads(rk_plain.decode("utf-8"))
            assert rk_obj["type"] == "m.room_key"
            alice_igs = vodozemac.InboundGroupSession(
                vodozemac.SessionKey(rk_obj["content"]["session_key"])
            )
            ev0 = json.loads(
                alice_igs.decrypt(
                    vodozemac.MegolmMessage.from_base64(captured["room_events_sent"][0]["ciphertext"])
                ).plaintext.decode("utf-8")
            )
            assert ev0["content"]["body"] == reply_text
            ev1 = json.loads(
                alice_igs.decrypt(
                    vodozemac.MegolmMessage.from_base64(captured["room_events_sent"][1]["ciphertext"])
                ).plaintext.decode("utf-8")
            )
            srv, mid = parse_mxc_uri(ev1["content"]["file"]["url"])
            dec_reply_att = decrypt_v2_attachment_bytes(
                captured["media"][(srv, mid)], ev1["content"]["file"]
            )
            assert dec_reply_att.decode("utf-8") == reply_att_text
        finally:
            server.shutdown()
            server.server_close()

    log("self-test 6/6: Base58 recovery key + backup decrypt + full bidirectional mock HTTP setup & verify-and-reply ok")
    log("ALL SELF-TESTS PASSED!")
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Independent Rust vodozemac Matrix E2EE interoperability peer."
    )
    parser.add_argument(
        "--self-test",
        action="store_true",
        help="Run local offline self-test without Synapse.",
    )
    sub = parser.add_subparsers(dest="command")

    p_setup = sub.add_parser("setup", help="Log in and upload device_keys + 20 signed OTKs.")
    p_setup.add_argument("--homeserver", required=True)
    p_setup.add_argument("--user", required=True)
    p_setup.add_argument("--password", required=True)
    p_setup.add_argument("--state-file", required=True)
    p_setup.add_argument("--device-name", default="Vodozemac Interop Peer")

    p_verify = sub.add_parser(
        "verify-and-reply",
        help="Accept invite, decrypt Plasma messages/attachments/backup, and reply with vodozemac.",
    )
    p_verify.add_argument("--state-file", required=True)
    p_verify.add_argument("--expected-sender", required=True)
    p_verify.add_argument("--expected-text", required=True)
    p_verify.add_argument("--expected-attachment-text", required=True)
    p_verify.add_argument("--reply-text", required=True)
    p_verify.add_argument("--reply-attachment-text", required=True)
    p_verify.add_argument("--result-file", required=True)
    p_verify.add_argument("--backup-file", default=None)
    p_verify.add_argument("--timeout", type=float, default=60.0)

    sub.add_parser("self-test", help="Run local offline self-test without Synapse.")
    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    if args.self_test or args.command == "self-test":
        return cmd_self_test(args)
    if args.command == "setup":
        return cmd_setup(args)
    if args.command == "verify-and-reply":
        return cmd_verify_and_reply(args)
    parser.print_help()
    return 2


if __name__ == "__main__":
    try:
        sys.exit(main())
    except Exception as exc:
        log(f"FATAL ERROR: {exc}")
        raise
