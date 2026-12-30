"""E2EE（/api/v1 端到端加密）协议实现。

契约唯一事实源：docs/E2EE.md（阶段 1：仅服务端）。
密码学参数：Noise_NK_25519_ChaChaPoly_SHA256，prologue = b"pi-eink-e2ee/v1"。
依赖 cryptography，由 install.sh / scripts/ci_local.sh 安装到 ~/.pi/eink/pydeps；
缺库时 E2EE 整体不可用（enabled=false / 503 e2ee_unavailable），绝不静默降级。

日志与错误响应只包含错误码，绝不包含私钥、token 或明文。
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import io
import json
import math
import os
import secrets
import struct
import sys
import threading
import time
from email.message import Message
from pathlib import Path
from urllib.parse import unquote, urlsplit


def _ensure_pydeps() -> None:
    """把 cryptography 所在依赖目录加入 sys.path（PEP 668 环境不装系统 site-packages）。

    测试会改 HOME 为临时目录，所以必须同时尝试真实用户 home（pwd 数据库）。
    """
    candidates = []
    env = (os.environ.get("PI_EINK_PYDEPS") or os.environ.get("EINK_PYDEPS") or "").strip()
    if env:
        candidates.append(Path(env).expanduser())
    try:
        import pwd

        candidates.append(Path(pwd.getpwuid(os.getuid()).pw_dir) / ".pi/eink/pydeps")
    except Exception:
        pass
    try:
        candidates.append(Path.home() / ".pi/eink/pydeps")
    except Exception:
        pass
    seen = set()
    for path in candidates:
        try:
            text = str(path)
            if text in seen:
                continue
            seen.add(text)
            if path.is_dir() and text not in sys.path:
                sys.path.insert(0, text)
        except Exception:
            continue


_ensure_pydeps()

try:
    from cryptography.hazmat.primitives.asymmetric.x25519 import (
        X25519PrivateKey,
        X25519PublicKey,
    )
    from cryptography.hazmat.primitives.ciphers.aead import ChaCha20Poly1305
    from cryptography.hazmat.primitives.serialization import Encoding, PublicFormat

    _CRYPTO_OK = True
except Exception:
    X25519PrivateKey = None
    X25519PublicKey = None
    ChaCha20Poly1305 = None
    Encoding = None
    PublicFormat = None
    _CRYPTO_OK = False


# ---------------------------------------------------------------- 协议常量

PROTOCOL = "Noise_NK_25519_ChaChaPoly_SHA256"
PROLOGUE = b"pi-eink-e2ee/v1"
REQUEST_AAD_PREFIX = b"pi-eink-e2ee/v1 request:"
RESPONSE_AAD_PREFIX = b"pi-eink-e2ee/v1 response:"
KEYPAIR_FILE = "daemon-keypair.json"
KEYPAIR_VERSION = 1
PAIR_GRANTS_FILE = "pair-tokens.json"
PAIR_TOKEN_TTL = 60 * 60
PAIR_TOKEN_MAX = 32
RID_MAX = 4096

MAX_HANDSHAKE_BODY = 1024
MAX_RPC_BODY = 16 * 1024 * 1024
TIME_WINDOW = 300
HANDSHAKE_REPLAY_TTL = 600
HANDSHAKE_REPLAY_MAX = 8192
HANDSHAKE_RATE_WINDOW = 600
HANDSHAKE_RATE_MAX = 60
SESSION_IDLE = 2 * 3600
SESSION_ABSOLUTE = 24 * 3600
SESSION_MAX = 256
RID_TTL = 600
MAX_FRAME_LEN = 1024 * 1024
MAX_DATA_CHUNK = 256 * 1024
MAX_HEADERS_LEN = 8 * 1024
MAX_PATH_LEN = 8192

HEADER_WHITELIST = (
    "Authorization",
    "Accept-Language",
    "X-Eink-Lang",
    "Last-Event-ID",
    "Content-Type",
    "Accept",
)
_HEADER_WHITELIST_MAP = {name.lower(): name for name in HEADER_WHITELIST}

_LOWER_HEX = set("0123456789abcdef")


class NoiseError(ValueError):
    """Noise 握手/传输失败。"""


class EnvelopeError(ValueError):
    """RPC 信封不合法。"""


def available() -> bool:
    """cryptography 是否可用（缺库时 E2EE 整体不可用）。"""
    return bool(_CRYPTO_OK)


def legacy_plaintext_allowed() -> bool:
    """仅测试/旧端兼容用的临时开关（默认关闭）：允许明文 /api/v1 旧窗口。

    生产默认严格：明文 /api/v1（含 /pair）一律 426 e2ee_required；新 App 走
    `/api/v1/e2ee/*` 加密握手与 RPC，不依赖此开关。
    """
    raw = (os.environ.get("EINK_E2EE_LEGACY_PLAINTEXT") or "").strip().lower()
    return raw in ("1", "true", "yes", "on")


def required() -> bool:
    """默认要求 E2EE；仅 EINK_E2EE_LEGACY_PLAINTEXT 真值时允许明文旧窗口。"""
    return not legacy_plaintext_allowed()


def _now() -> float:
    return time.time()


# ------------------------------------------------------------- 基础原语


def _sha256(data: bytes) -> bytes:
    return hashlib.sha256(data).digest()


def _hkdf2(chaining_key: bytes, ikm: bytes) -> tuple:
    """Noise §4.3 的 HKDF-SHA256 两输出构造。"""
    temp = hmac.new(chaining_key, ikm, hashlib.sha256).digest()
    out1 = hmac.new(temp, b"\x01", hashlib.sha256).digest()
    out2 = hmac.new(temp, out1 + b"\x02", hashlib.sha256).digest()
    return out1, out2


def _x25519_pub(priv: bytes) -> bytes:
    key = X25519PrivateKey.from_private_bytes(priv)
    return key.public_key().public_bytes(Encoding.Raw, PublicFormat.Raw)


def _x25519_dh(priv: bytes, pub: bytes) -> bytes:
    shared = X25519PrivateKey.from_private_bytes(priv).exchange(
        X25519PublicKey.from_public_bytes(pub)
    )
    if shared == b"\x00" * 32:
        # 低阶点：Noise 要求 DH 输出全零时中止
        raise NoiseError("low order public key")
    return shared


def b64_std(raw: bytes) -> str:
    return base64.b64encode(raw).decode("ascii")


def b64url(raw: bytes) -> str:
    return base64.urlsafe_b64encode(raw).rstrip(b"=").decode("ascii")


def fingerprint(pub: bytes) -> str:
    return "sha256:" + hashlib.sha256(pub).hexdigest()


def _noise_nonce(counter: int) -> bytes:
    # Noise §5.1：nonce = 4 字节零 || 8 字节小端计数器
    return b"\x00" * 4 + struct.pack("<Q", counter)


def seal(key: bytes, nonce: bytes, plaintext: bytes, aad: bytes) -> bytes:
    return ChaCha20Poly1305(key).encrypt(nonce, plaintext, aad)


def open_sealed(key: bytes, nonce: bytes, ciphertext: bytes, aad: bytes) -> bytes:
    return ChaCha20Poly1305(key).decrypt(nonce, ciphertext, aad)


class NoiseNK:
    """Noise_NK_25519_ChaChaPoly_SHA256 握手状态机（rev 34，含 pre-message `<- s`）。

    prologue 可参数化：契约默认 PROLOGUE；官方向量使用向量自带的
    init_prologue/resp_prologue（“John Galt”），两者都逐字节验证。
    """

    def __init__(self, remote_static: bytes, prologue: bytes = PROLOGUE):
        if not isinstance(remote_static, bytes) or len(remote_static) != 32:
            raise NoiseError("remote static key must be 32 bytes")
        name = PROTOCOL.encode("ascii")
        if len(name) <= 32:
            h = name + b"\x00" * (32 - len(name))
        else:
            h = _sha256(name)
        self.h = h
        self.ck = h
        self.k = None
        self.n = 0
        self.prologue = prologue
        self._rs = remote_static
        self._mix_hash(prologue)
        # pre-message `<- s`：responder 静态公钥在初始化时混入 h
        self._mix_hash(remote_static)
        self._e_priv = None
        self._remote_e = None

    def _mix_hash(self, data: bytes) -> None:
        self.h = _sha256(self.h + data)

    def _mix_key(self, ikm: bytes) -> None:
        self.ck, self.k = _hkdf2(self.ck, ikm)
        self.n = 0

    def _encrypt_ad(self, plaintext: bytes) -> bytes:
        if self.k is None:
            raise NoiseError("missing cipher key")
        ct = ChaCha20Poly1305(self.k).encrypt(_noise_nonce(self.n), plaintext, self.h)
        self.n += 1
        return ct

    def _decrypt_ad(self, ciphertext: bytes) -> bytes:
        if self.k is None:
            raise NoiseError("missing cipher key")
        try:
            pt = ChaCha20Poly1305(self.k).decrypt(_noise_nonce(self.n), ciphertext, self.h)
        except Exception as exc:
            raise NoiseError("decrypt failed") from exc
        self.n += 1
        return pt

    def write_message1(self, payload: bytes, ephemeral: bytes | None = None) -> bytes:
        """initiator `-> e, es`：输出 e.pub || AEAD(payload)。"""
        e_priv = ephemeral or secrets.token_bytes(32)
        e_pub = _x25519_pub(e_priv)
        self._mix_hash(e_pub)
        self._mix_key(_x25519_dh(e_priv, self._rs))
        ct = self._encrypt_ad(payload)
        self._mix_hash(ct)
        self._e_priv = e_priv
        return e_pub + ct

    def read_message1(self, message: bytes, local_static: bytes) -> bytes:
        """responder 读 `-> e, es`。"""
        if len(message) < 48:
            raise NoiseError("message1 too short")
        e_pub = message[:32]
        self._mix_hash(e_pub)
        self._mix_key(_x25519_dh(local_static, e_pub))
        ct = message[32:]
        pt = self._decrypt_ad(ct)
        self._mix_hash(ct)
        self._remote_e = e_pub
        return pt

    def write_message2(
        self, local_static: bytes, payload: bytes, ephemeral: bytes | None = None
    ) -> bytes:
        """responder `<- e, ee`：输出 e.pub || AEAD(payload)。"""
        if self._remote_e is None:
            raise NoiseError("message1 not read yet")
        e_priv = ephemeral or secrets.token_bytes(32)
        e_pub = _x25519_pub(e_priv)
        self._mix_hash(e_pub)
        self._mix_key(_x25519_dh(e_priv, self._remote_e))
        ct = self._encrypt_ad(payload)
        self._mix_hash(ct)
        self._e_priv = e_priv
        return e_pub + ct

    def read_message2(self, message: bytes) -> bytes:
        """initiator 读 `<- e, ee`。"""
        if self._e_priv is None:
            raise NoiseError("message1 not written yet")
        if len(message) < 48:
            raise NoiseError("message2 too short")
        e_pub = message[:32]
        self._mix_hash(e_pub)
        self._mix_key(_x25519_dh(self._e_priv, e_pub))
        ct = message[32:]
        pt = self._decrypt_ad(ct)
        self._mix_hash(ct)
        return pt

    def split(self) -> tuple:
        """返回 (k1, k2)：k1 = initiator→responder，k2 = responder→initiator。"""
        return _hkdf2(self.ck, b"")


# ---------------------------------------------------------- 密钥文件（0600）


_KEY_LOCK = threading.RLock()


def keypair_path(srv) -> Path:
    """静态密钥路径：<state>/daemon-keypair.json，state 由 srv.TOKEN_FILE 推导。"""
    return Path(srv.TOKEN_FILE).parent / KEYPAIR_FILE


def _fsync_dir(path: Path) -> None:
    try:
        fd = os.open(str(path), os.O_RDONLY)
    except OSError:
        return
    try:
        os.fsync(fd)
    except OSError:
        pass
    finally:
        os.close(fd)


def _atomic_write_0600(path: Path, payload: bytes) -> None:
    """原子写：tmp 名含 pid + 随机、0600、fsync、os.replace。"""
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_name("%s.%d.%s.tmp" % (path.name, os.getpid(), secrets.token_hex(6)))
    fd = os.open(str(tmp), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
        os.chmod(tmp, 0o600)
        os.replace(tmp, path)
        _fsync_dir(path.parent)
    except Exception:
        try:
            os.unlink(tmp)
        except OSError:
            pass
        raise


def _warn_permissions(path: Path) -> None:
    try:
        mode = path.stat().st_mode & 0o777
    except OSError:
        return
    if not mode & 0o077:
        return
    try:
        os.chmod(path, 0o600)
        print("e2ee: daemon-keypair.json 权限过宽 (0%o)，已收紧为 0600" % mode, flush=True)
    except OSError:
        print("e2ee: daemon-keypair.json 权限过宽 (0%o)，无法收紧" % mode, flush=True)


def _read_keypair_file(path: Path):
    try:
        raw = path.read_text(encoding="utf-8")
        obj = json.loads(raw)
    except Exception:
        return None
    if not isinstance(obj, dict):
        return None
    if obj.get("v") != KEYPAIR_VERSION or isinstance(obj.get("v"), bool):
        return None
    pub_b64 = obj.get("publicKeyB64")
    sec_b64 = obj.get("secretKeyB64")
    if not isinstance(pub_b64, str) or not isinstance(sec_b64, str):
        return None
    try:
        pub = base64.b64decode(pub_b64, validate=True)
        secret = base64.b64decode(sec_b64, validate=True)
    except Exception:
        return None
    if len(pub) != 32 or len(secret) != 32:
        return None
    if b64_std(pub) != pub_b64 or b64_std(secret) != sec_b64:
        return None
    try:
        if _x25519_pub(secret) != pub:
            return None
    except Exception:
        return None
    return {"public": pub, "secret": secret, "fingerprint": fingerprint(pub)}


def ensure_keypair(srv):
    """读取静态密钥；不存在则生成、损坏则告警重生成；绝不覆盖已有有效密钥。"""
    if not available():
        return None
    path = keypair_path(srv)
    with _KEY_LOCK:
        keypair = _read_keypair_file(path)
        if keypair is not None:
            _warn_permissions(path)
            return keypair
        if path.exists():
            print(
                "e2ee: daemon-keypair.json 损坏，重新生成静态密钥（已 pin 的客户端需重新配对）",
                flush=True,
            )
        secret = secrets.token_bytes(32)
        pub = _x25519_pub(secret)
        payload = json.dumps(
            {
                "v": KEYPAIR_VERSION,
                "publicKeyB64": b64_std(pub),
                "secretKeyB64": b64_std(secret),
            },
            ensure_ascii=False,
            indent=2,
        ) + "\n"
        _atomic_write_0600(path, payload.encode("utf-8"))
        _warn_permissions(path)
        return {"public": pub, "secret": secret, "fingerprint": fingerprint(pub)}


def startup(srv) -> bool:
    """启动钩子：有 cryptography 时确保静态密钥已生成；不可用/失败返回 False。"""
    if not available():
        return False
    try:
        return ensure_keypair(srv) is not None
    except Exception:
        return False


def info(srv) -> dict:
    """GET /api/v1/e2ee/info 载荷（契约 §4.1）。"""
    out = {
        "version": 1,
        "enabled": False,
        "required": required(),
        "publicKey": "",
        "fingerprint": "",
        "protocol": PROTOCOL,
        "prologue": PROLOGUE.decode("ascii"),
    }
    if not available():
        return out
    try:
        keypair = ensure_keypair(srv)
    except Exception:
        keypair = None
    if keypair is None:
        return out
    out["enabled"] = True
    out["publicKey"] = b64_std(keypair["public"])
    out["fingerprint"] = keypair["fingerprint"]
    return out


# ------------------------------------------------------ 一次性配对令牌（0600）


_PAIR_TOKEN_LOCK = threading.RLock()


def pair_token_path(srv) -> Path:
    return Path(srv.TOKEN_FILE).parent / PAIR_GRANTS_FILE


def _pair_token_digest(token: str) -> str:
    return hashlib.sha256(token.encode("utf-8")).hexdigest()


def _pair_tokens_locked(path: Path, now: float) -> list:
    try:
        obj = json.loads(path.read_text(encoding="utf-8"))
    except Exception:
        return []
    raw = obj.get("tokens") if isinstance(obj, dict) else None
    if not isinstance(raw, list):
        return []
    out = []
    for item in raw:
        if not isinstance(item, dict):
            continue
        digest = item.get("sha256")
        expires = item.get("expiresAt")
        if not _is_lower_hex(digest, 64):
            continue
        if isinstance(expires, bool) or not isinstance(expires, (int, float)):
            continue
        if float(expires) <= now:
            continue
        out.append({"sha256": digest, "expiresAt": float(expires)})
    return out


def _write_pair_tokens_locked(path: Path, entries: list) -> None:
    payload = json.dumps({"v": 1, "tokens": entries}, separators=(",", ":")) + "\n"
    _atomic_write_0600(path, payload.encode("utf-8"))


def issue_pairing_token(srv, ttl: float = PAIR_TOKEN_TTL, now: float | None = None) -> str:
    """签发一次性、短 TTL 的配对令牌（只存 sha256，不把主令牌放进配对码）。"""
    now = _now() if now is None else float(now)
    token = secrets.token_urlsafe(32)
    entry = {"sha256": _pair_token_digest(token), "expiresAt": now + max(1.0, float(ttl))}
    path = pair_token_path(srv)
    with _PAIR_TOKEN_LOCK:
        entries = _pair_tokens_locked(path, now)
        entries.append(entry)
        if len(entries) > PAIR_TOKEN_MAX:
            entries = entries[-PAIR_TOKEN_MAX:]
        _write_pair_tokens_locked(path, entries)
    return token


def consume_pairing_token(srv, token, now: float | None = None) -> bool:
    """校验并消费一次性配对令牌；成功即从文件移除（写失败则 fail-closed）。"""
    if not isinstance(token, str) or not token or len(token) > 200:
        return False
    now = _now() if now is None else float(now)
    digest = _pair_token_digest(token)
    path = pair_token_path(srv)
    with _PAIR_TOKEN_LOCK:
        entries = _pair_tokens_locked(path, now)
        match = None
        for index, entry in enumerate(entries):
            if hmac.compare_digest(entry["sha256"], digest):
                match = index
                break
        if match is None:
            return False
        entries.pop(match)
        try:
            _write_pair_tokens_locked(path, entries)
        except Exception:
            return False
        return True


# ---------------------------------------------- 会话表 / 重放 / 限流（进程内）


_LOCK = threading.RLock()
_SESSIONS: dict = {}
_HANDSHAKE_REPLAY: dict = {}
_HANDSHAKE_RATE: dict = {}


class _Session:
    """一次握手建立的会话；对象自持密钥副本，逐出会话表不影响在途流。"""

    __slots__ = ("sid", "c1", "c2", "created", "last_used", "rids")

    def __init__(self, sid: str, c1: bytes, c2: bytes, now: float):
        self.sid = sid
        self.c1 = c1
        self.c2 = c2
        self.created = now
        self.last_used = now
        self.rids = {}


def _is_lower_hex(text, length: int) -> bool:
    return isinstance(text, str) and len(text) == length and all(c in _LOWER_HEX for c in text)


def _is_sid(sid) -> bool:
    return _is_lower_hex(sid, 32)


def _is_rid(rid) -> bool:
    return _is_lower_hex(rid, 32)


def _session_expired(session: _Session, now: float) -> bool:
    return (now - session.last_used > SESSION_IDLE) or (now - session.created > SESSION_ABSOLUTE)


def _prune_sessions_locked(now: float) -> None:
    for sid in list(_SESSIONS):
        if _session_expired(_SESSIONS[sid], now):
            _SESSIONS.pop(sid, None)


def _create_session(sid: str, c1: bytes, c2: bytes, now: float) -> None:
    with _LOCK:
        _prune_sessions_locked(now)
        if len(_SESSIONS) >= SESSION_MAX:
            # 逐出最旧（last_used 最小）；已有会话对象自持密钥，在途 SSE 不受影响
            oldest = min(_SESSIONS.items(), key=lambda item: item[1].last_used)[0]
            _SESSIONS.pop(oldest, None)
        _SESSIONS[sid] = _Session(sid, c1, c2, now)


def _get_session(sid: str, now: float):
    if not _is_sid(sid):
        return None
    with _LOCK:
        session = _SESSIONS.get(sid)
        if session is None:
            return None
        if _session_expired(session, now):
            _SESSIONS.pop(sid, None)
            return None
        return session


def _touch(session: _Session, now: float) -> None:
    with _LOCK:
        session.last_used = now


def _use_rid(session: _Session, rid: str, now: float) -> bool:
    """会话内 rid 原子登记；返回 False 表示重放。"""
    with _LOCK:
        cutoff = now - RID_TTL
        for key in [k for k, v in session.rids.items() if v < cutoff]:
            session.rids.pop(key, None)
        if rid in session.rids or len(session.rids) >= RID_MAX:
            return False
        session.rids[rid] = now
        return True


def _handshake_replay_register(rid: str, now: float) -> bool:
    """全局握手 rid 去重（TTL 600s / 上限 8192，逐出最旧）；False 表示重放。"""
    with _LOCK:
        seen = _HANDSHAKE_REPLAY.get(rid)
        if seen is not None and now - seen < HANDSHAKE_REPLAY_TTL:
            return False
        cutoff = now - HANDSHAKE_REPLAY_TTL
        if len(_HANDSHAKE_REPLAY) > 64:
            for key in [k for k, v in _HANDSHAKE_REPLAY.items() if v < cutoff]:
                _HANDSHAKE_REPLAY.pop(key, None)
        _HANDSHAKE_REPLAY.pop(rid, None)
        if len(_HANDSHAKE_REPLAY) >= HANDSHAKE_REPLAY_MAX:
            # dict 保持插入顺序：逐出最旧
            while len(_HANDSHAKE_REPLAY) >= HANDSHAKE_REPLAY_MAX:
                _HANDSHAKE_REPLAY.pop(next(iter(_HANDSHAKE_REPLAY)))
        _HANDSHAKE_REPLAY[rid] = now
        return True


def _rate_allow(ip: str, now: float) -> bool:
    """按 IP 握手限流：窗口 600s 内最多 60 次。"""
    with _LOCK:
        if len(_HANDSHAKE_RATE) > 512:
            for key in list(_HANDSHAKE_RATE):
                fresh = [t for t in _HANDSHAKE_RATE[key] if now - t < HANDSHAKE_RATE_WINDOW]
                if fresh:
                    _HANDSHAKE_RATE[key] = fresh
                else:
                    _HANDSHAKE_RATE.pop(key, None)
        stamps = [t for t in _HANDSHAKE_RATE.get(ip, []) if now - t < HANDSHAKE_RATE_WINDOW]
        if len(stamps) >= HANDSHAKE_RATE_MAX:
            _HANDSHAKE_RATE[ip] = stamps
            return False
        stamps.append(now)
        _HANDSHAKE_RATE[ip] = stamps
        return True


def reset_for_tests() -> None:
    """测试隔离：清空会话表、握手重放缓存与限流计数（不动磁盘密钥文件）。"""
    with _LOCK:
        _SESSIONS.clear()
        _HANDSHAKE_REPLAY.clear()
        _HANDSHAKE_RATE.clear()


# ------------------------------------------------------------ 小工具


def _send_bytes(handler, code: int, body: bytes, ctype: str, extra=()) -> None:
    handler.send_response(code)
    handler.send_header("Content-Type", ctype)
    handler.send_header("Content-Length", str(len(body)))
    handler.send_header("X-Content-Type-Options", "nosniff")
    handler.send_header("Cache-Control", "no-store")
    for key, value in extra:
        handler.send_header(key, value)
    try:
        handler.end_headers()
        handler.wfile.write(body)
    except (BrokenPipeError, ConnectionResetError):
        handler.close_connection = True


def _send_json(handler, code: int, payload) -> None:
    body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
    _send_bytes(handler, code, body, "application/json; charset=utf-8")


def _ip_of(handler, srv) -> str:
    getter = getattr(srv, "client_ip", None) or getattr(srv, "peer_ip", None)
    if callable(getter):
        try:
            ip = getter(handler)
            if ip:
                return str(ip)
        except Exception:
            pass
    addr = getattr(handler, "client_address", None)
    return str(addr[0]) if addr else ""


def _read_body(handler, cap: int):
    """读取 Content-Length 指定的 body；超过 cap 返回 (b"", True)。"""
    raw_len = (handler.headers.get("Content-Length") or "").strip()
    try:
        length = int(raw_len) if raw_len else 0
    except ValueError:
        length = 0
    if length < 0:
        length = 0
    if length > cap:
        return b"", True
    data = handler.rfile.read(length) if length > 0 else b""
    return data or b"", False


def _api_module(srv):
    api_mod = getattr(srv, "api", None)
    if api_mod is None:
        import importlib

        api_mod = importlib.import_module("api")
    return api_mod


def _b64_decode_strict(raw: str) -> bytes:
    if raw == "":
        return b""
    if len(raw) % 4:
        raise EnvelopeError("bad base64 length")
    try:
        data = base64.b64decode(raw, validate=True)
    except Exception as exc:
        raise EnvelopeError("bad base64") from exc
    if base64.b64encode(data).decode("ascii") != raw:
        raise EnvelopeError("non-canonical base64")
    return data


# ------------------------------------------------------------ 4.2 handshake


def _handshake_payload_ok(payload: bytes, now: float) -> bool:
    try:
        obj = json.loads(payload.decode("utf-8"))
    except Exception:
        return False
    if not isinstance(obj, dict):
        return False
    version = obj.get("v")
    if isinstance(version, bool) or version != 1:
        return False
    ts = obj.get("ts")
    if isinstance(ts, bool) or not isinstance(ts, (int, float)):
        return False
    try:
        ts_val = float(ts)
    except (OverflowError, ValueError):
        return False
    if not math.isfinite(ts_val) or abs(now - ts_val) > TIME_WINDOW:
        return False
    rid = obj.get("rid")
    if not _is_rid(rid):
        return False
    return _handshake_replay_register(rid, now)


def handle_handshake(handler, srv) -> None:
    """POST /api/v1/e2ee/handshake（明文 HTTP，body = Noise NK 消息 1）。"""
    if not available():
        _send_json(handler, 503, {"error": "e2ee_unavailable"})
        return
    now = _now()
    if not _rate_allow(_ip_of(handler, srv), now):
        _send_json(handler, 429, {"error": "too_many_attempts"})
        return
    body, too_big = _read_body(handler, MAX_HANDSHAKE_BODY)
    if too_big:
        handler.close_connection = True
        _send_json(handler, 400, {"error": "e2ee_bad_handshake"})
        return
    try:
        keypair = ensure_keypair(srv)
    except Exception:
        keypair = None
    if keypair is None:
        _send_json(handler, 503, {"error": "e2ee_unavailable"})
        return
    try:
        noise = NoiseNK(keypair["public"])
        payload = noise.read_message1(body, keypair["secret"])
        if not _handshake_payload_ok(payload, _now()):
            raise NoiseError("bad handshake payload")
        ack = json.dumps({"v": 1, "ok": True}, separators=(",", ":")).encode("utf-8")
        message2 = noise.write_message2(keypair["secret"], ack)
        c1, c2 = noise.split()
    except Exception:
        _send_json(handler, 400, {"error": "e2ee_bad_handshake"})
        return
    sid = secrets.token_hex(16)
    _create_session(sid, c1, c2, _now())
    _send_bytes(
        handler,
        200,
        message2,
        "application/octet-stream",
        extra=[("X-Pi-E2EE-Session", sid)],
    )


# ---------------------------------------------------------------- 4.3 rpc


def _open_envelope(session: _Session, sid: str, raw: bytes) -> dict:
    if len(raw) < 12 + 16:
        raise EnvelopeError("body too short")
    nonce = raw[:12]
    ciphertext = raw[12:]
    aad = REQUEST_AAD_PREFIX + sid.encode("ascii")
    try:
        plain = open_sealed(session.c1, nonce, ciphertext, aad)
    except Exception as exc:
        raise EnvelopeError("decrypt failed") from exc
    try:
        obj = json.loads(plain.decode("utf-8"))
    except Exception as exc:
        raise EnvelopeError("bad json") from exc
    if not isinstance(obj, dict):
        raise EnvelopeError("not an object")
    version = obj.get("v")
    if isinstance(version, bool) or version != 1:
        raise EnvelopeError("bad version")
    ts = obj.get("ts")
    if isinstance(ts, bool) or not isinstance(ts, (int, float)):
        raise EnvelopeError("bad ts")
    try:
        ts_val = float(ts)
    except (OverflowError, ValueError) as exc:
        raise EnvelopeError("bad ts") from exc
    if not math.isfinite(ts_val):
        raise EnvelopeError("bad ts")
    rid = obj.get("rid")
    if not _is_rid(rid):
        raise EnvelopeError("bad rid")
    method = obj.get("method")
    if not isinstance(method, str):
        raise EnvelopeError("bad method")
    path = obj.get("path")
    if not isinstance(path, str):
        raise EnvelopeError("bad path")
    headers = obj.get("headers", {})
    if headers is None:
        headers = {}
    if not isinstance(headers, dict):
        raise EnvelopeError("bad headers")
    body_b64 = obj.get("body", "")
    if not isinstance(body_b64, str):
        raise EnvelopeError("bad body")
    return {
        "ts": ts_val,
        "rid": rid,
        "method": method,
        "path": path,
        "headers": headers,
        "body_b64": body_b64,
    }


def _inner_path_ok(path: str) -> bool:
    """内层 path 校验：必须以 /api/v1/ 开头，禁止递归 e2ee 与越界路径。"""
    if not isinstance(path, str) or not path.startswith("/api/v1/"):
        return False
    if len(path) > MAX_PATH_LEN:
        return False
    if "#" in path:
        return False
    if any(ord(ch) < 0x20 or ord(ch) == 0x7F or ch == " " for ch in path):
        return False
    split = urlsplit(path)
    if split.scheme or split.netloc:
        return False
    raw = split.path
    # _parts() 会 unquote：原路径与解码 1~2 层后的路径都要拦
    for variant in (raw, unquote(raw), unquote(unquote(raw))):
        if "\\" in variant:
            return False
        if variant == "/api/v1/e2ee" or variant.startswith("/api/v1/e2ee/"):
            return False
        if any(seg in ("..", ".") for seg in variant.split("/")):
            return False
    return True


def _inner_headers(raw_headers: dict, outer_handler, srv) -> Message:
    """信封 headers → 内层 headers（白名单，未知忽略；非法直接拒绝）。"""
    if not isinstance(raw_headers, dict):
        raise EnvelopeError("bad headers")
    total = 0
    picked = {}
    for key, value in raw_headers.items():
        if not isinstance(key, str) or not isinstance(value, str):
            raise EnvelopeError("non-string header")
        if "\r" in key or "\n" in key or "\r" in value or "\n" in value:
            raise EnvelopeError("header contains CR/LF")
        total += len(key) + len(value)
        if total > MAX_HEADERS_LEN:
            raise EnvelopeError("headers too large")
        canonical = _HEADER_WHITELIST_MAP.get(key.lower())
        if canonical:
            picked[canonical] = value
    headers = Message()
    for name, value in picked.items():
        headers[name] = value
    # 外层受信任的 X-Real-IP（client_ip 只采信回环连接上的该头）供内层限流/日志
    outer_ip = _ip_of(outer_handler, srv)
    if outer_ip:
        headers["X-Real-IP"] = outer_ip
    return headers


class _FrameWriter:
    """把内层 handler 的 wfile 写出内容封装成密文帧流（head/data/end）。"""

    def __init__(self, outer, session: _Session, sid: str):
        self.outer = outer
        self.session = session
        self.sid = sid
        self.index = 0
        self.head_sent = False
        self._outer_headers_sent = False

    def _ensure_outer_headers(self) -> None:
        if self._outer_headers_sent:
            return
        self._outer_headers_sent = True
        self.outer.send_response(200)
        self.outer.send_header("Content-Type", "application/octet-stream")
        self.outer.send_header("Cache-Control", "no-store")
        self.outer.send_header("X-Accel-Buffering", "no")
        self.outer.send_header("Connection", "close")
        self.outer.end_headers()

    def _emit(self, payload: dict) -> None:
        self._ensure_outer_headers()
        data = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        aad = (
            RESPONSE_AAD_PREFIX
            + self.sid.encode("ascii")
            + b":"
            + str(self.index).encode("ascii")
        )
        nonce = os.urandom(12)
        ct = seal(self.session.c2, nonce, data, aad)
        frame = struct.pack(">I", 12 + len(ct)) + nonce + ct
        self.index += 1
        self.outer.wfile.write(frame)
        self.outer.wfile.flush()

    def head(self, status: int, headers: dict) -> None:
        if self.head_sent:
            return
        self.head_sent = True
        self._emit({"v": 1, "kind": "head", "status": int(status), "headers": headers})

    def write(self, data) -> None:
        if isinstance(data, str):
            data = data.encode("utf-8")
        elif isinstance(data, (bytearray, memoryview)):
            data = bytes(data)
        if not data:
            return
        if not self.head_sent:
            self.head(200, {"Content-Type": "application/octet-stream"})
        for offset in range(0, len(data), MAX_DATA_CHUNK):
            chunk = data[offset:offset + MAX_DATA_CHUNK]
            self._emit(
                {"v": 1, "kind": "data", "b64": base64.b64encode(chunk).decode("ascii")}
            )

    def flush(self) -> None:
        try:
            if self._outer_headers_sent:
                self.outer.wfile.flush()
        except (BrokenPipeError, ConnectionResetError, OSError):
            pass

    def end(self) -> None:
        if not self.head_sent:
            self.head(200, {"Content-Type": "application/octet-stream"})
        self._emit({"v": 1, "kind": "end"})


class _InnerHandler:
    """RPC 内层隔离 handler：只提供 api.py 用到的接口，不透传内层 headers 到外层响应。"""

    def __init__(self, outer, method: str, path: str, headers: Message, body: bytes,
                 writer: _FrameWriter):
        self._outer = outer
        self.command = method
        self.path = path
        self.headers = headers
        self.rfile = io.BytesIO(body or b"")
        self.wfile = writer
        self.client_address = getattr(outer, "client_address", ("", 0))
        # SSE 的 _peer_closed() 依赖外层 socket；缺了它流会零帧立即结束
        self.connection = getattr(outer, "connection", None)
        self.close_connection = False
        self._e2ee_inner = True
        self._status = 200
        self._header_list = []

    def send_response(self, code, message=None) -> None:
        self._status = int(code)

    def send_header(self, key, value) -> None:
        self._header_list.append((str(key), str(value)))

    def end_headers(self) -> None:
        headers = {}
        for key, value in self._header_list:
            if key.lower() in ("content-length", "connection", "transfer-encoding"):
                continue
            headers[key] = value
        self._header_list = []
        self.wfile.head(self._status, headers)

    def send_error(self, code, message=None, explain=None) -> None:
        self.send_response(int(code))
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.end_headers()
        self.wfile.write(json.dumps({"error": "error"}).encode("utf-8"))


def handle_rpc(handler, srv) -> None:
    """POST /api/v1/e2ee/rpc：解密信封 → 隔离内层派发 → 加密帧流响应。"""
    if not available():
        _send_json(handler, 503, {"error": "e2ee_unavailable"})
        return
    raw, too_big = _read_body(handler, MAX_RPC_BODY)
    if too_big:
        handler.close_connection = True
        _send_json(handler, 413, {"error": "e2ee_too_large"})
        return
    sid = (handler.headers.get("X-Pi-E2EE-Session") or "").strip()
    now = _now()
    session = _get_session(sid, now)
    if session is None:
        _send_json(handler, 401, {"error": "e2ee_session_expired"})
        return
    try:
        env = _open_envelope(session, sid, raw)
    except Exception:
        _send_json(handler, 400, {"error": "e2ee_bad_envelope"})
        return
    if abs(now - env["ts"]) > TIME_WINDOW:
        _send_json(handler, 400, {"error": "e2ee_stale"})
        return
    if not _use_rid(session, env["rid"], now):
        _send_json(handler, 400, {"error": "e2ee_replay"})
        return
    method = env["method"]
    path = env["path"]
    if method not in ("GET", "POST", "DELETE") or not _inner_path_ok(path):
        _send_json(handler, 400, {"error": "e2ee_bad_envelope"})
        return
    try:
        headers = _inner_headers(env["headers"], handler, srv)
        body = _b64_decode_strict(env["body_b64"])
    except Exception:
        _send_json(handler, 400, {"error": "e2ee_bad_envelope"})
        return
    headers["Content-Length"] = str(len(body))
    _touch(session, now)
    writer = _FrameWriter(handler, session, sid)
    inner = _InnerHandler(handler, method, path, headers, body, writer)
    api_mod = _api_module(srv)
    try:
        writer._ensure_outer_headers()
        if method == "GET":
            api_mod.handle_get(inner, srv)
        elif method == "POST":
            api_mod.handle_post(inner, srv)
        else:
            api_mod.handle_delete(inner, srv)
    except (BrokenPipeError, ConnectionResetError, ConnectionAbortedError):
        handler.close_connection = True
        return
    except Exception as err:  # 只回错误类型，不带可能含凭据的报文
        print("e2ee: inner dispatch failed (%s)" % type(err).__name__, flush=True)
        if not writer.head_sent:
            try:
                inner.send_response(500)
                inner.send_header("Content-Type", "application/json; charset=utf-8")
                inner.end_headers()
                inner.wfile.write(b'{"error":"internal_error"}')
            except Exception:
                pass
    try:
        writer.end()
    except (BrokenPipeError, ConnectionResetError, OSError):
        pass
    handler.close_connection = True
    _touch(session, _now())


# ------------------------------------------------------------- required 门


_PUBLIC_ENDPOINTS = {
    ("GET", ("health",)),
    ("GET", ("e2ee", "info")),
    ("POST", ("e2ee", "handshake")),
    ("POST", ("e2ee", "rpc")),
}


def required_blocked(handler, parts, method: str) -> bool:
    """默认严格要求下，明文 /api/v1 业务端点（鉴权前）返回 426 e2ee_required。"""
    if not required():
        return False
    if getattr(handler, "_e2ee_inner", False):
        return False
    return (method.upper(), tuple(parts)) not in _PUBLIC_ENDPOINTS
