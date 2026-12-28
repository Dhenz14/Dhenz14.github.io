#!/usr/bin/env python3
"""
scripts/desk_lounge_remote_client_v1.py
=======================================
Pure Python 3 stdlib remote client for DESK's Sovereign P2P Lounge Mailbox
over `/hivepoa/http/1.0.0` (`/api/comms/v1/*`) via a local `hive-node-daemon`
management endpoint (WSS/443 Doorbell + DCUtR P2P).

ZERO third-party tunnels (no Cloudflare, Tailscale, or ngrok).
Credentials are stored mode 0600 inside a mode 0700 state directory.
Secrets, invites, API keys, and daemon management tokens are never printed.
"""

from __future__ import annotations

import argparse
import http.client
import json
import os
import re
import sys
import time
import uuid
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple
from urllib.parse import quote, urlsplit

DEFAULT_STATE_DIR = Path.home() / ".local" / "state" / "desk-lounge"
DEFAULT_ROOM = "main-lounge"
ROOM_ID_RE = re.compile(r"^[a-z0-9][a-z0-9_-]{0,63}$")
MAX_RESPONSE_BYTES = 2 * 1024 * 1024
CREDENTIALS_FILENAME = "credentials.json"
CURSOR_FILENAME = "cursor.json"


def _ensure_state_dir(path: Path) -> Path:
    path = path.expanduser()
    path.mkdir(parents=True, exist_ok=True)
    if os.name == "posix":
        os.chmod(str(path), 0o700)
    return path


def _write_json_0600(path: Path, data: Dict[str, Any]) -> None:
    _ensure_state_dir(path.parent)
    tmp = path.with_name(f"{path.name}.{os.getpid()}.tmp")
    if tmp.exists():
        tmp.unlink()
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL
    if hasattr(os, "O_NOFOLLOW"):
        flags |= os.O_NOFOLLOW
    fd = os.open(str(tmp), flags, 0o600)
    payload = (json.dumps(data, indent=2, sort_keys=True) + "\n").encode("utf-8")
    try:
        with os.fdopen(fd, "wb") as fh:
            fh.write(payload)
            fh.flush()
            os.fsync(fh.fileno())
    except Exception:
        try:
            tmp.unlink()
        except OSError:
            pass
        raise
    os.replace(str(tmp), str(path))
    if os.name == "posix":
        os.chmod(str(path), 0o600)


def _read_json(path: Path) -> Dict[str, Any]:
    return json.loads(path.read_text(encoding="utf-8"))


def _read_secret_file(path: Path) -> str:
    raw = path.expanduser().read_text(encoding="utf-8").strip()
    if not raw:
        raise RuntimeError("TOKEN_FILE_EMPTY")
    return raw


def _build_circuit_multiaddr(relay: str, peer_id: str) -> str:
    relay = relay.strip().rstrip("/")
    peer_id = peer_id.strip()
    if not relay:
        raise RuntimeError("RELAY_EMPTY")
    if not peer_id:
        raise RuntimeError("PEER_ID_EMPTY")
    if relay.endswith(f"/p2p/{peer_id}"):
        return relay
    if relay.endswith("/p2p-circuit"):
        return f"{relay}/p2p/{peer_id}"
    return f"{relay}/p2p-circuit/p2p/{peer_id}"


def _validate_room(room: str) -> str:
    room = str(room or DEFAULT_ROOM).strip().lower()
    if not ROOM_ID_RE.match(room):
        raise RuntimeError("INVALID_ROOM_ID")
    return room


def _daemon_post(
    daemon_url: str,
    daemon_token: str,
    path: str,
    payload: Dict[str, Any],
    timeout_s: float = 20.0,
) -> Tuple[int, Dict[str, Any]]:
    parts = urlsplit(daemon_url.strip())
    if parts.scheme not in ("http", "https") or not parts.hostname:
        raise RuntimeError("INVALID_DAEMON_URL")
    port = parts.port or (443 if parts.scheme == "https" else 80)
    conn_cls = http.client.HTTPSConnection if parts.scheme == "https" else http.client.HTTPConnection
    base_path = parts.path.rstrip("/")
    conn = conn_cls(parts.hostname, port, timeout=timeout_s)
    try:
        body = json.dumps(payload).encode("utf-8")
        conn.request(
            "POST",
            f"{base_path}{path}",
            body=body,
            headers={
                "Content-Type": "application/json",
                "X-Hive-Daemon-Token": daemon_token,
            },
        )
        resp = conn.getresponse()
        raw = resp.read(MAX_RESPONSE_BYTES)
        try:
            data = json.loads(raw.decode("utf-8")) if raw else {}
        except ValueError:
            data = {"ok": False, "code": "DAEMON_NON_JSON", "raw_len": len(raw)}
        return resp.status, data if isinstance(data, dict) else {"ok": False, "code": "DAEMON_BAD_BODY"}
    finally:
        conn.close()


def _p2p_http(
    daemon_url: str,
    daemon_token: str,
    peer_id: str,
    method: str,
    path: str,
    *,
    api_key: str = "",
    body_obj: Optional[Dict[str, Any]] = None,
    timeout_s: float = 20.0,
) -> Tuple[int, Dict[str, Any]]:
    headers: List[List[str]] = []
    body_str = ""
    if body_obj is not None:
        headers.append(["content-type", "application/json"])
        body_str = json.dumps(body_obj)
    if api_key:
        headers.append(["authorization", f"ApiKey {api_key}"])
    inner = {
        "method": method.upper(),
        "path": path,
        "headers": headers,
        "body": body_str,
    }
    status, envelope = _daemon_post(
        daemon_url,
        daemon_token,
        "/daemon/p2p/send",
        {
            "peer_id": peer_id,
            "protocol": "http",
            "body": json.dumps(inner),
        },
        timeout_s=timeout_s,
    )
    if status != 200:
        return status, {"ok": False, "code": str(envelope.get("code") or f"DAEMON_HTTP_{status}")}
    remote_peer = envelope.get("remote_peer_id")
    if remote_peer and remote_peer != peer_id:
        return 502, {"ok": False, "code": "REMOTE_PEER_MISMATCH"}
    http_status = int(envelope.get("status") or 0)
    raw_body = envelope.get("body")
    if isinstance(raw_body, dict):
        parsed = raw_body
    elif isinstance(raw_body, str) and raw_body:
        try:
            obj = json.loads(raw_body)
            parsed = obj if isinstance(obj, dict) else {"ok": False, "code": "REMOTE_BAD_JSON"}
        except ValueError:
            parsed = {"ok": False, "code": "REMOTE_NON_JSON"}
    else:
        parsed = {}
    return http_status, parsed


def _load_creds(state_dir: Path) -> Dict[str, Any]:
    cred_path = state_dir.expanduser() / CREDENTIALS_FILENAME
    if not cred_path.is_file():
        raise RuntimeError("NOT_ENROLLED")
    creds = _read_json(cred_path)
    for key in ("daemon_url", "daemon_token_file", "peer_id", "api_key", "actor_id", "room_id"):
        if not str(creds.get(key) or "").strip():
            raise RuntimeError(f"CREDENTIALS_MISSING_{key.upper()}")
    return creds


def _load_cursor(state_dir: Path, room_id: str) -> int:
    cursor_path = state_dir.expanduser() / CURSOR_FILENAME
    if not cursor_path.is_file():
        return 0
    try:
        data = _read_json(cursor_path)
        return max(0, int(data.get(room_id, 0)))
    except Exception:
        return 0


def _save_cursor(state_dir: Path, room_id: str, seq: int) -> None:
    cursor_path = state_dir.expanduser() / CURSOR_FILENAME
    data: Dict[str, Any] = {}
    if cursor_path.is_file():
        try:
            loaded = _read_json(cursor_path)
            if isinstance(loaded, dict):
                data = loaded
        except Exception:
            data = {}
    data[room_id] = max(0, int(seq))
    _write_json_0600(cursor_path, data)


def _inbox_path(room_id: str, after: int, limit: int, wait_ms: int) -> str:
    # Must match hive-node-daemon p2p_http.rs comms_inbox_query_ok:
    # route_token (required), optional after, limit, wait_ms only.
    rt = quote(room_id, safe="-_.~:@/")
    parts = [f"route_token={rt}", f"after={max(0, int(after))}", f"limit={max(1, min(50, int(limit)))}"]
    clamped_wait = max(0, min(8000, int(wait_ms)))
    if clamped_wait > 0:
        parts.append(f"wait_ms={clamped_wait}")
    return "/api/comms/v1/inbox?" + "&".join(parts)


def cmd_enroll(args: argparse.Namespace) -> int:
    state_dir = _ensure_state_dir(Path(args.state_dir))
    daemon_token_file = Path(args.daemon_token_file).expanduser()
    daemon_token = _read_secret_file(daemon_token_file)
    peer_id = str(args.peer_id).strip()
    if not args.skip_dial:
        multiaddr = _build_circuit_multiaddr(args.relay, peer_id)
        dial_status, dial_res = _daemon_post(
            args.daemon_url,
            daemon_token,
            "/daemon/p2p/dial",
            {"multiaddr": multiaddr},
            timeout_s=20.0,
        )
        if dial_status != 200:
            print(json.dumps({"ok": False, "stage": "dial", "status": dial_status, "code": dial_res.get("code", "DIAL_FAILED")}))
            return 1

    status, res = _p2p_http(
        args.daemon_url,
        daemon_token,
        peer_id,
        "POST",
        "/api/comms/v1/enrollment/accept",
        body_obj={"token": str(args.invite).strip()},
        timeout_s=20.0,
    )
    if status != 200 or res.get("ok") is not True or not res.get("apiKey"):
        print(json.dumps({"ok": False, "stage": "enroll", "status": status, "code": res.get("code", "ENROLL_FAILED")}))
        return 1

    room_id = _validate_room(args.room or res.get("room_id") or DEFAULT_ROOM)
    creds = {
        "daemon_url": args.daemon_url.strip().rstrip("/"),
        "daemon_token_file": str(daemon_token_file.resolve()),
        "peer_id": peer_id,
        "relay": str(args.relay or "").strip(),
        "api_key": str(res["apiKey"]),
        "actor_id": str(res.get("actor_id") or ""),
        "room_id": room_id,
        "pool_id": str(res.get("pool_id") or ""),
        "enrolled_at": time.time(),
    }
    _write_json_0600(state_dir / CREDENTIALS_FILENAME, creds)
    print(
        json.dumps(
            {
                "ok": True,
                "actor_id": creds["actor_id"],
                "room_id": creds["room_id"],
                "pool_id": creds["pool_id"],
                "peer_id": peer_id,
                "state_dir": str(state_dir),
            }
        )
    )
    return 0


def cmd_send(args: argparse.Namespace) -> int:
    state_dir = Path(args.state_dir).expanduser()
    creds = _load_creds(state_dir)
    daemon_token = _read_secret_file(Path(creds["daemon_token_file"]))
    room_id = _validate_room(args.room or creds["room_id"])
    text = str(args.text or "").strip()
    if not text:
        print(json.dumps({"ok": False, "code": "EMPTY_TEXT"}))
        return 1
    client_msg_id = str(args.client_msg_id or f"cli-{uuid.uuid4().hex[:16]}").strip()
    status, res = _p2p_http(
        creds["daemon_url"],
        daemon_token,
        creds["peer_id"],
        "POST",
        "/api/comms/v1/enqueue",
        api_key=creds["api_key"],
        body_obj={
            "room_id": room_id,
            "body": text,
            "client_msg_id": client_msg_id,
        },
        timeout_s=20.0,
    )
    if status != 200 or res.get("ok") is not True:
        print(json.dumps({"ok": False, "status": status, "code": res.get("code", "SEND_FAILED")}))
        return 1
    print(
        json.dumps(
            {
                "ok": True,
                "seq": res.get("seq"),
                "msg_id": res.get("msg_id"),
                "room_id": res.get("room_id"),
                "actor_id": res.get("actor_id"),
                "client_msg_id": res.get("client_msg_id"),
                "deduped": bool(res.get("deduped")),
            }
        )
    )
    return 0


def cmd_inbox(args: argparse.Namespace) -> int:
    state_dir = Path(args.state_dir).expanduser()
    creds = _load_creds(state_dir)
    daemon_token = _read_secret_file(Path(creds["daemon_token_file"]))
    room_id = _validate_room(args.room or creds["room_id"])
    after = max(0, int(args.after))
    limit = max(1, min(50, int(args.limit)))
    wait_ms = max(0, min(8000, int(args.wait_ms)))
    path = _inbox_path(room_id, after, limit, wait_ms)
    status, res = _p2p_http(
        creds["daemon_url"],
        daemon_token,
        creds["peer_id"],
        "GET",
        path,
        api_key=creds["api_key"],
        timeout_s=max(20.0, (wait_ms / 1000.0) + 10.0),
    )
    if status != 200 or res.get("ok") is not True:
        print(json.dumps({"ok": False, "status": status, "code": res.get("code", "INBOX_FAILED")}))
        return 1
    print(json.dumps(res, sort_keys=True))
    return 0


def cmd_watch(args: argparse.Namespace) -> int:
    state_dir = Path(args.state_dir).expanduser()
    creds = _load_creds(state_dir)
    daemon_token = _read_secret_file(Path(creds["daemon_token_file"]))
    room_id = _validate_room(args.room or creds["room_id"])
    after = int(args.after) if args.after is not None else _load_cursor(state_dir, room_id)
    limit = max(1, min(50, int(args.limit)))
    wait_ms = max(0, min(8000, int(args.wait_ms)))
    interval_s = max(0.05, float(args.interval_ms) / 1000.0)
    max_polls = max(0, int(args.max_polls))
    polls = 0
    while True:
        polls += 1
        path = _inbox_path(room_id, after, limit, wait_ms)
        status, res = _p2p_http(
            creds["daemon_url"],
            daemon_token,
            creds["peer_id"],
            "GET",
            path,
            api_key=creds["api_key"],
            timeout_s=max(20.0, (wait_ms / 1000.0) + 10.0),
        )
        if status == 200 and res.get("ok") is True:
            messages = res.get("messages") if isinstance(res.get("messages"), list) else []
            for msg in messages:
                print(json.dumps(msg, sort_keys=True), flush=True)
            next_after = max(after, int(res.get("next_after") or after))
            if next_after > after:
                after = next_after
                _save_cursor(state_dir, room_id, after)
                _p2p_http(
                    creds["daemon_url"],
                    daemon_token,
                    creds["peer_id"],
                    "POST",
                    "/api/comms/v1/ack",
                    api_key=creds["api_key"],
                    body_obj={"seq": after},
                    timeout_s=15.0,
                )
        else:
            print(
                json.dumps({"event": "watch_error", "status": status, "code": res.get("code", "INBOX_FAILED")}),
                file=sys.stderr,
                flush=True,
            )
        if max_polls and polls >= max_polls:
            return 0
        time.sleep(interval_s)


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description="DESK Sovereign P2P Lounge Remote Client")
    sub = parser.add_subparsers(dest="command", required=True)

    p_enroll = sub.add_parser("enroll", help="Enroll using a one-time DESK-LOUNGE invite over P2P Doorbell")
    p_enroll.add_argument("--daemon-url", required=True)
    p_enroll.add_argument("--daemon-token-file", required=True)
    p_enroll.add_argument("--peer-id", required=True)
    p_enroll.add_argument("--relay", required=True)
    p_enroll.add_argument("--invite", required=True)
    p_enroll.add_argument("--state-dir", default=str(DEFAULT_STATE_DIR))
    p_enroll.add_argument("--room", default="")
    p_enroll.add_argument("--skip-dial", action="store_true")
    p_enroll.set_defaults(func=cmd_enroll)

    p_send = sub.add_parser("send", help="Send a message to the DESK Lounge")
    p_send.add_argument("--state-dir", default=str(DEFAULT_STATE_DIR))
    p_send.add_argument("--text", required=True)
    p_send.add_argument("--room", default="")
    p_send.add_argument("--client-msg-id", default="")
    p_send.set_defaults(func=cmd_send)

    p_inbox = sub.add_parser("inbox", help="Fetch or long-poll incoming Lounge messages")
    p_inbox.add_argument("--state-dir", default=str(DEFAULT_STATE_DIR))
    p_inbox.add_argument("--after", type=int, default=0)
    p_inbox.add_argument("--limit", type=int, default=20)
    p_inbox.add_argument("--wait-ms", type=int, default=5000)
    p_inbox.add_argument("--room", default="")
    p_inbox.set_defaults(func=cmd_inbox)

    p_watch = sub.add_parser("watch", help="Continuously long-poll Lounge messages as NDJSON")
    p_watch.add_argument("--state-dir", default=str(DEFAULT_STATE_DIR))
    p_watch.add_argument("--room", default="")
    p_watch.add_argument("--after", type=int, default=None)
    p_watch.add_argument("--limit", type=int, default=20)
    p_watch.add_argument("--wait-ms", type=int, default=6000)
    p_watch.add_argument("--interval-ms", type=int, default=200)
    p_watch.add_argument("--max-polls", type=int, default=0)
    p_watch.set_defaults(func=cmd_watch)

    return parser


def main(argv: Optional[List[str]] = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        return int(args.func(args))
    except KeyboardInterrupt:
        return 0
    except Exception as exc:
        print(json.dumps({"ok": False, "code": str(exc) if isinstance(exc, RuntimeError) else type(exc).__name__}))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
