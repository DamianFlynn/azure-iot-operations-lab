#!/usr/bin/env python3
"""A tiny MQTT 5 test client using only the Python standard library (no paho, no mosquitto).

It exists so the operator host needs nothing installed to test the external listener, and so the
test prints the broker's own MQTT 5 reason codes (0x87 = Not authorized, 0x86 = Bad user name or
password, 0x8C = Bad authentication method) instead of a library's paraphrase.

  mqtt5_probe.py --host 127.0.0.1 --port 18883 --cafile aio-ca.pem --server-name localhost \
      --cert sensor-01.pem --key sensor-01.key --client-id sensor-01 \
      publish lab/edge01/sensor-01/telemetry '{"t":21.5}'
  mqtt5_probe.py ... --sat-token-file token.jwt --client-id reader-1 subscribe 'lab/#' --wait 20
  mqtt5_probe.py ... --sat-token-file op.jwt --client-id op-1 statestore-set lab_sites sites.jsonl
  mqtt5_probe.py ... --sat-token-file op.jwt --client-id op-1 statestore-get lab_sites

The state store actions follow Learn "State store protocol": RESP3-style payload, QoS 1 request to the system
topic with a response topic and correlation data, and the MQTT 5 user property __ts (a hybrid logical clock) on SET.

Exit code 0 when every reason code was Success / Granted QoS, 1 otherwise, 2 on a transport error.
"""
import argparse
import json
import socket
import ssl
import struct
import sys
import time

REASONS = {
    0x00: "Success", 0x01: "Granted QoS 1", 0x02: "Granted QoS 2", 0x10: "No matching subscribers",
    0x80: "Unspecified error", 0x84: "Unsupported protocol version", 0x85: "Client identifier not valid",
    0x86: "Bad user name or password", 0x87: "Not authorized", 0x88: "Server unavailable",
    0x8C: "Bad authentication method", 0x8F: "Topic filter invalid", 0x90: "Topic name invalid",
    0x97: "Quota exceeded", 0x99: "Payload format invalid",
}


def reason(code):
    return f"0x{code:02X} {REASONS.get(code, '?')}"


def varint(n):
    out = bytearray()
    while True:
        b, n = n % 128, n // 128
        out.append(b | (0x80 if n else 0))
        if not n:
            return bytes(out)


def utf8(s):
    b = s.encode()
    return struct.pack("!H", len(b)) + b


def packet(first, body):
    return bytes([first]) + varint(len(body)) + body


def read_exact(sock, n):
    buf = b""
    while len(buf) < n:
        chunk = sock.recv(n - len(buf))
        if not chunk:
            raise ConnectionError("connection closed by broker")
        buf += chunk
    return buf


def read_packet(sock):
    first = read_exact(sock, 1)[0]
    mult, length = 1, 0
    while True:
        b = read_exact(sock, 1)[0]
        length += (b & 0x7F) * mult
        mult *= 128
        if not b & 0x80:
            break
    return first, read_exact(sock, length) if length else b""


def read_varint(buf, i):
    mult, val = 1, 0
    while True:
        b = buf[i]
        i += 1
        val += (b & 0x7F) * mult
        mult *= 128
        if not b & 0x80:
            return val, i


def text_props(buf):
    """Content type (0x03) and user properties (0x26) of a PUBLISH; stops at a property it does not know."""
    sizes = {0x01: 1, 0x02: 4, 0x23: 2}
    out, i = {}, 0

    def text():
        nonlocal i
        n = struct.unpack("!H", buf[i:i + 2])[0]
        value = buf[i + 2:i + 2 + n].decode(errors="replace")
        i += 2 + n
        return value

    while i < len(buf):
        kind = buf[i]
        i += 1
        if kind == 0x26:
            key = text()
            out[key] = text()
        elif kind in (0x03, 0x08, 0x09):
            out[{0x03: "content-type", 0x08: "response-topic", 0x09: "correlation"}[kind]] = text()
        elif kind == 0x0B:
            _, i = read_varint(buf, i)
        elif kind in sizes:
            i += sizes[kind]
        else:
            break
    return out


STATESTORE_TOPIC = "statestore/v1/FA9AE35F-2F64-47CD-9BFF-08E2B32A0FE8/command/invoke"


def resp3(*parts):
    out = b"*%d\r\n" % len(parts)
    for part in parts:
        out += b"$%d\r\n" % len(part) + part + b"\r\n"
    return out


def statestore(sock, client_id, parts, set_ts):
    """One state store request/response. Returns the response payload (bytes) or None."""
    resp_topic = f"clients/{client_id}/services/statestore/_any_/command/invoke/response"
    sock.sendall(packet(0x82, struct.pack("!H", 1) + varint(0) + utf8(resp_topic) + b"\x01"))
    while True:
        first, body = read_packet(sock)
        if first >> 4 == 9:
            break
    plen, i = read_varint(body, 2)
    if body[i + plen] >= 0x80:
        print(f"SUBSCRIBE {resp_topic} -> SUBACK {reason(body[i + plen])}")
        return None
    corr = b"lab-%d" % int(time.time() * 1000)
    props = b"\x08" + utf8(resp_topic) + b"\x09" + struct.pack("!H", len(corr)) + corr
    if set_ts:  # HLC {wallClock}:{counter}:{nodeId}
        props += b"\x26" + utf8("__ts") + utf8(f"{int(time.time() * 1000)}:0:{client_id}")
    payload = resp3(*parts)
    sock.sendall(packet(0x32, utf8(STATESTORE_TOPIC) + struct.pack("!H", 2) + varint(len(props)) + props + payload))
    deadline = time.time() + 10
    sock.settimeout(2)
    while time.time() < deadline:
        try:
            first, body = read_packet(sock)
        except socket.timeout:
            continue
        if first >> 4 == 4:
            code = body[2] if len(body) > 2 else 0
            print(f"PUBLISH {STATESTORE_TOPIC} -> PUBACK {reason(code)}")
            if code >= 0x80:
                return None
        elif first >> 4 == 3:
            qos = (first >> 1) & 3
            tlen = struct.unpack("!H", body[:2])[0]
            i = 2 + tlen
            pid = body[i:i + 2] if qos else None
            i += 2 if qos else 0
            plen, i = read_varint(body, i)
            if qos == 1:
                sock.sendall(packet(0x40, pid))
            return body[i + plen:]
    print("no state store response within 10 s")
    return None


def connect(args):
    ctx = ssl.create_default_context(cafile=args.cafile)
    if args.cert:
        ctx.load_cert_chain(args.cert, args.key)
    raw = socket.create_connection((args.host, args.port), timeout=args.timeout)
    sock = ctx.wrap_socket(raw, server_hostname=args.server_name or args.host)
    cert = sock.getpeercert()
    sans = [v for k, v in cert.get("subjectAltName", ())]
    print(f"TLS {sock.version()} ok; server SANs {sans}")

    props = b""
    if args.sat_token_file:
        token = open(args.sat_token_file, "rb").read().strip()
        props += b"\x15" + utf8("K8S-SAT") + b"\x16" + struct.pack("!H", len(token)) + token
    flags = 0x02  # clean start
    payload = utf8(args.client_id)
    if args.username:
        flags |= 0x80
        payload += utf8(args.username)
    if args.mqtt311:  # protocol level 4: no properties anywhere (IoT Hub's classic MQTT profile)
        body = utf8("MQTT") + bytes([4, flags]) + struct.pack("!H", 30) + payload
    else:
        body = utf8("MQTT") + bytes([5, flags]) + struct.pack("!H", 30) + varint(len(props)) + props + payload
    sock.sendall(packet(0x10, body))
    first, body = read_packet(sock)
    if first >> 4 == 14:  # DISCONNECT instead of CONNACK
        print(f"CONNECT -> DISCONNECT {reason(body[0]) if body else ''}")
        return None, False
    if first >> 4 != 2:
        print(f"CONNECT -> unexpected packet type {first >> 4}")
        return None, False
    code = body[1]
    print(f"CONNECT as '{args.client_id}' -> CONNACK {reason(code)}")
    return sock, code == 0


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--host", required=True)
    p.add_argument("--port", type=int, default=8883)
    p.add_argument("--server-name", help="name to verify the server certificate against (SNI)")
    p.add_argument("--cafile", required=True, help="CA that issued the broker's server certificate")
    p.add_argument("--cert")
    p.add_argument("--key")
    p.add_argument("--sat-token-file", help="Kubernetes service account token: MQTT 5 enhanced auth K8S-SAT")
    p.add_argument("--username")
    p.add_argument("--client-id", required=True)
    p.add_argument("--mqtt311", action="store_true", help="MQTT 3.1.1 instead of 5 (publish only)")
    p.add_argument("--timeout", type=float, default=10)
    sub = p.add_subparsers(dest="action", required=True)
    sub.add_parser("connect")
    pp = sub.add_parser("publish")
    pp.add_argument("topic")
    pp.add_argument("message")
    pp.add_argument("--expiry", type=int, default=0, help="MQTT 5 message expiry interval, seconds (0 = none)")
    sp = sub.add_parser("subscribe")
    sp.add_argument("topic")
    sp.add_argument("--wait", type=float, default=15, help="seconds to listen")
    sp.add_argument("--count", type=int, default=0, help="stop after this many messages (0 = wait it out)")
    sp.add_argument("--payload-only", action="store_true", help="print only raw payloads on stdout (status on stderr)")
    sp.add_argument("--save", help="write the raw bytes of the last payload to this file (a snapshot, for example)")
    sp.add_argument("--props", action="store_true", help="print content type and MQTT 5 user properties too")
    ss = sub.add_parser("statestore-set")
    ss.add_argument("key")
    ss.add_argument("file", help="value: a file (a data flow dataset is JSON lines)")
    sg = sub.add_parser("statestore-get")
    sg.add_argument("key")
    args = p.parse_args()
    if not hasattr(args, "payload_only"):
        args.payload_only = False
    global payload_out
    payload_out = sys.stdout
    if args.payload_only:
        sys.stdout = sys.stderr

    try:
        sock, ok = connect(args)
    except (ssl.SSLError, ConnectionError, OSError) as e:
        print(f"TRANSPORT {type(e).__name__}: {e}")
        return 2
    if not ok:
        return 1
    good = True
    try:
        if args.action == "publish":
            pprops = b"\x02" + struct.pack("!I", args.expiry) if args.expiry else b""  # message expiry interval
            body = (utf8(args.topic) + struct.pack("!H", 1) + (b"" if args.mqtt311 else varint(len(pprops)) + pprops)
                    + args.message.encode())
            sock.sendall(packet(0x32, body))  # QoS 1
            first, body = read_packet(sock)
            if first >> 4 == 4:
                code = body[2] if len(body) > 2 else 0
                print(f"PUBLISH {args.topic} -> PUBACK {reason(code)}")
                good = code in (0x00, 0x10)
            else:
                print(f"PUBLISH -> packet type {first >> 4} {reason(body[0]) if body else ''}")
                good = False
        elif args.action in ("statestore-set", "statestore-get"):
            if args.action == "statestore-set":
                resp = statestore(sock, args.client_id, [b"SET", args.key.encode(), open(args.file, "rb").read()], True)
            else:
                resp = statestore(sock, args.client_id, [b"GET", args.key.encode()], False)
            text = (resp or b"").decode(errors="replace")
            print(f"STATESTORE {args.action[11:].upper()} {args.key} -> {text.splitlines()[0] if text else 'no response'}")
            if args.action == "statestore-get" and text.startswith("$") and not text.startswith("$-1"):
                print("\n".join(text.splitlines()[1:]))
            good = bool(resp) and not text.startswith("-")
        elif args.action == "subscribe":
            body = struct.pack("!H", 1) + varint(0) + utf8(args.topic) + b"\x01"
            sock.sendall(packet(0x82, body))
            pending = []  # a broker may deliver retained messages before the SUBACK
            while True:
                first, body = read_packet(sock)
                if first >> 4 == 9:
                    break
                if first >> 4 == 3:
                    pending.append((first, body))
            plen, i = read_varint(body, 2)  # packet id, then the properties length
            codes = list(body[i + plen:])
            print(f"SUBSCRIBE {args.topic} -> SUBACK {', '.join(reason(c) for c in codes)}")
            good = all(c < 0x80 for c in codes)
            if good:
                deadline, seen, last_ping = time.time() + args.wait, 0, time.time()
                sock.settimeout(1)
                while time.time() < deadline and (not args.count or seen < args.count):
                    if time.time() - last_ping > 20:  # keepalive is 30 s: ping, or the broker closes at 45 s
                        sock.sendall(b"\xc0\x00")
                        last_ping = time.time()
                    if pending:
                        first, body = pending.pop(0)
                    else:
                        try:
                            first, body = read_packet(sock)
                        except socket.timeout:
                            continue
                    if first >> 4 != 3:
                        continue
                    qos = (first >> 1) & 3
                    retained = " (retained)" if first & 1 else ""
                    tlen = struct.unpack("!H", body[:2])[0]
                    topic = body[2:2 + tlen].decode()
                    i = 2 + tlen
                    pid = None
                    if qos:
                        pid = body[i:i + 2]
                        i += 2
                    plen, i = read_varint(body, i)
                    raw = body[i + plen:]
                    if args.props:
                        print(f"PROPS {topic} {json.dumps(text_props(body[i:i + plen]))}")
                    if args.save:
                        with open(args.save, "wb") as out:
                            out.write(raw)
                        print(f"SAVED {topic} {len(raw)} bytes to {args.save}")
                        raw = b""
                    msg = raw.decode(errors="replace")
                    if args.payload_only:  # the raw payload alone on stdout (status lines went to stderr)
                        payload_out.write(msg + "\n")
                        payload_out.flush()
                    else:
                        try:  # one line per message, even when the sender pretty-prints JSON
                            msg = json.dumps(json.loads(msg), separators=(",", ":"), sort_keys=True)
                        except ValueError:
                            pass
                        print(f"MESSAGE {topic} {msg}{retained}")
                    seen += 1
                    if qos == 1:
                        sock.sendall(packet(0x40, pid))
                print(f"received {seen} message(s)")
        sock.sendall(packet(0xE0, b"\x00"))
    except (ConnectionError, OSError) as e:
        print(f"TRANSPORT {type(e).__name__}: {e}")
        return 2
    finally:
        sock.close()
    return 0 if good else 1


if __name__ == "__main__":
    sys.exit(main())
