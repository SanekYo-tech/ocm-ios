"""A local stand-in for the OpenCode gateway: records every request it receives, verbatim,
and answers a chat-completions call with a finished one-token stream.

usage: capture_server.py <port> <log.jsonl> [mode]
  mode "http" (default): plain HTTP/1.1 listener that answers.
  mode "tls": accepts TCP, stores the first bytes (the TLS ClientHello) and closes.
"""
import base64
import json
import socket
import sys
import threading
import time

port = int(sys.argv[1])
log_path = sys.argv[2]
mode = sys.argv[3] if len(sys.argv) > 3 else "http"

SSE = (
    'data: {"id":"chatcmpl-probe","object":"chat.completion.chunk","created":1,"model":"probe",'
    '"choices":[{"index":0,"delta":{"role":"assistant","content":"pong"},"finish_reason":null}]}\n\n'
    'data: {"id":"chatcmpl-probe","object":"chat.completion.chunk","created":1,"model":"probe",'
    '"choices":[{"index":0,"delta":{},"finish_reason":"stop"}],'
    '"usage":{"prompt_tokens":10,"completion_tokens":1,"total_tokens":11}}\n\n'
    "data: [DONE]\n\n"
).encode()


def record(entry):
    entry["at"] = time.time()
    with open(log_path, "a", encoding="utf-8") as handle:
        handle.write(json.dumps(entry) + "\n")


def read_head(conn):
    data = b""
    while b"\r\n\r\n" not in data and len(data) < 65536:
        part = conn.recv(65536)
        if not part:
            break
        data += part
    return data


def handle_http(conn):
    conn.settimeout(30)
    try:
        for _ in range(5):
            raw = read_head(conn)
            if not raw:
                break
            head, _, rest = raw.partition(b"\r\n\r\n")
            lines = head.split(b"\r\n")
            headers = []
            for line in lines[1:]:
                name, sep, value = line.partition(b":")
                headers.append([name.decode("latin-1"), value.strip().decode("latin-1") if sep else ""])
            length = 0
            for name, value in headers:
                if name.lower() == "content-length":
                    length = int(value)
            body = rest
            while len(body) < length:
                part = conn.recv(65536)
                if not part:
                    break
                body += part
            record({
                "kind": "request",
                "line": lines[0].decode("latin-1"),
                "headers": headers,
                "body": body[:400000].decode("utf-8", "replace"),
                "body_bytes": len(body),
            })
            if lines[0].startswith(b"POST"):
                payload = SSE
                conn.sendall(
                    b"HTTP/1.1 200 OK\r\n"
                    b"Content-Type: text/event-stream\r\n"
                    b"Cache-Control: no-cache\r\n"
                    b"Content-Length: " + str(len(payload)).encode() + b"\r\n"
                    b"Connection: close\r\n\r\n" + payload
                )
                break
            payload = b'{"data":[]}'
            conn.sendall(
                b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: "
                + str(len(payload)).encode() + b"\r\nConnection: close\r\n\r\n" + payload
            )
            break
    except Exception as error:  # the client may hang up at any point
        record({"kind": "error", "error": repr(error)})
    finally:
        conn.close()


def handle_tls(conn):
    try:
        conn.settimeout(10)
        raw = b""
        # Read until the TCP stream goes quiet: the whole ClientHello may span several reads.
        while True:
            try:
                part = conn.recv(65536)
            except socket.timeout:
                break
            if not part:
                break
            raw += part
            if len(raw) > 262144:
                break
        record({"kind": "clienthello", "bytes": len(raw), "b64": base64.b64encode(raw[:16384]).decode()})
    finally:
        conn.close()


def serve():
    with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as server:
        server.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        server.bind(("127.0.0.1", port))
        server.listen(16)
        record({"kind": "listening", "port": port, "mode": mode})
        while True:
            conn, _ = server.accept()
            target = handle_tls if mode == "tls" else handle_http
            threading.Thread(target=target, args=(conn,), daemon=True).start()


serve()
