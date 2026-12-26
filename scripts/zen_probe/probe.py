"""Asks the free OpenCode gateway several ways and prints what it answered each time.

The point is to learn what the gateway keys its free allowance on. Every request here goes
over this script's own TLS stack, so what varies is only the shape of the request:

  bare      the app's old headers and body, no system prompt;
  official  the official client's header set and body layout, still without a prompt;
  replay    the request captured from the official client itself, prompt and tools included.

If `bare` is answered, nothing about the shape matters on this network. If only the official
binary is answered (the workflow runs it too), the gateway tells clients apart by their
TLS handshake.

usage: probe.py bare
       probe.py official
       probe.py replay <official-request.json>
"""
import http.client
import json
import random
import string
import sys
import time

HOST = "opencode.ai"
PATH = "/inference/openai/v1/chat/completions"
MODEL = "big-pickle"
ALPHABET = string.digits + string.ascii_uppercase + string.ascii_lowercase


def current_id():
    # Today's official client: 6 bytes of a descending timestamp + counter, then 14 random characters.
    value = (~((int(time.time() * 1000) << 12) + 1)) & ((1 << 48) - 1)
    return format(value, "012x") + "".join(random.choice(ALPHABET) for _ in range(14))


def hex_random(count):
    return "".join("%02x" % random.getrandbits(8) for _ in range(count))


def old_headers():
    # What the app sent before, for comparison.
    sid = "ses_" + format(int(time.time() * 1000), "012x") + format(random.getrandbits(16), "04x") \
        + "".join(random.choice(ALPHABET) for _ in range(10))
    return {
        "User-Agent": "opencode/1.19.5 ai-sdk/provider-utils/4.0.23 runtime/bun/1.4.4",
        "Authorization": "Bearer public",
        "Accept": "text/event-stream",
        "x-opencode-client": "cli",
        "x-opencode-project": "global",
        "x-opencode-request": "msg_" + hex_random(13),
        "x-opencode-session": sid,
        "x-opencode-session-id": sid,
    }


def official_headers():
    sid = "ses_" + current_id()
    trace, span, parent = hex_random(16), hex_random(8), hex_random(8)
    return [
        ("Authorization", "Bearer public"),
        ("Content-Type", "application/json"),
        ("User-Agent", "opencode/latest/2.6.7/cli"),
        ("b3", "%s-%s-1-%s" % (trace, span, parent)),
        ("traceparent", "00-%s-%s-01" % (trace, span)),
        ("x-opencode-client", "cli"),
        ("x-opencode-project", hex_random(20)),
        ("x-opencode-session", sid),
        ("x-opencode-session-id", sid),
        ("x-session-affinity", sid),
        ("x-session-id", sid),
    ]


def post(name, headers, body):
    conn = http.client.HTTPSConnection(HOST, timeout=120)
    payload = json.dumps(body, separators=(",", ":"), ensure_ascii=False)
    started = time.time()
    conn.request("POST", PATH, body=payload.encode("utf-8"), headers=dict(headers))
    response = conn.getresponse()
    data = response.read()
    conn.close()
    print("=" * 78)
    print("%s -> HTTP %d in %.0f ms" % (name, response.status, (time.time() - started) * 1000))
    for key, value in response.getheaders():
        if key.lower() in ("retry-after", "retry-after-ms", "content-type", "x-should-retry", "cf-ray"):
            print("   %s: %s" % (key, value))
    text = data.decode("utf-8", "replace")
    print("   body: " + (text[:1200] + " …" if len(text) > 1200 else text))
    return response.status, text


def small_body():
    return {
        "model": MODEL,
        "messages": [{"role": "user", "content": "ping"}],
        "stream": False,
        "stream_options": {"include_usage": True},
        "max_completion_tokens": 1,
    }


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "bare"
    if mode == "bare":
        post("bare (the app's old headers, no prompt)", old_headers(), small_body())
    elif mode == "official":
        post("official shape (no prompt)", official_headers(), small_body())
    elif mode == "replay":
        # The captured request as it is: its system prompt, its tools, its "pong" message, streaming.
        captured = json.load(open(sys.argv[2], encoding="utf-8"))
        post("replay (the official client's prompt and tools)", official_headers(), json.loads(captured["body"]))
    else:
        raise SystemExit("unknown mode: %s" % mode)


if __name__ == "__main__":
    main()
