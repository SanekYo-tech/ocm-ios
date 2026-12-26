"""Prints what a TLS ClientHello offers: version, cipher suites, compression and every
extension (named groups, key shares, signature algorithms, ALPN, ...), with its JA3.

usage: clienthello_dump.py <capture.jsonl> [more captures...]
Each capture holds {"kind":"clienthello","b64":"..."} lines written by capture_server.py.
"""
import base64
import hashlib
import json
import os
import sys

CIPHERS = {
    0x1301: "TLS_AES_128_GCM_SHA256", 0x1302: "TLS_AES_256_GCM_SHA384", 0x1303: "TLS_CHACHA20_POLY1305_SHA256",
    0x1304: "TLS_AES_128_CCM_SHA256", 0x1305: "TLS_AES_128_CCM_8_SHA256",
    0xc02b: "ECDHE-ECDSA-AES128-GCM-SHA256", 0xc02f: "ECDHE-RSA-AES128-GCM-SHA256",
    0xc02c: "ECDHE-ECDSA-AES256-GCM-SHA384", 0xc030: "ECDHE-RSA-AES256-GCM-SHA384",
    0xcca9: "ECDHE-ECDSA-CHACHA20-POLY1305", 0xcca8: "ECDHE-RSA-CHACHA20-POLY1305",
    0xc009: "ECDHE-ECDSA-AES128-SHA", 0xc013: "ECDHE-RSA-AES128-SHA",
    0xc00a: "ECDHE-ECDSA-AES256-SHA", 0xc014: "ECDHE-RSA-AES256-SHA",
    0x009c: "AES128-GCM-SHA256", 0x009d: "AES256-GCM-SHA384", 0x002f: "AES128-SHA", 0x0035: "AES256-SHA",
    0x000a: "DES-CBC3-SHA", 0xc023: "ECDHE-ECDSA-AES128-SHA256", 0xc027: "ECDHE-RSA-AES128-SHA256",
    0x009e: "DHE-RSA-AES128-GCM-SHA256", 0x0067: "DHE-RSA-AES256-SHA256", 0x006b: "DHE-RSA-AES256-SHA256x",
    0x003d: "DHE-RSA-AES256-SHA", 0x0033: "DHE-RSA-AES128-SHA", 0x009f: "DHE-RSA-AES256-GCM-SHA384",
    0xcc14: "ECDHE-ECDSA-AES128-CCM", 0xcc15: "ECDHE-ECDSA-AES256-CCM", 0xcc13: "ECDHE-ECDSA-AES128-SHA256-CCM",
    0xc012: "ECDHE-RSA-3DES-EDE-CBC-SHA", 0xc008: "ECDHE-ECDSA-3DES-EDE-CBC-SHA", 0x0016: "DHE-RSA-3DES-EDE-CBC-SHA",
    0x00ba: "DHE-RSA-AES128-CCM-8", 0x00a9: "PSK-AES128-CCM-SHA256",
}
GROUPS = {
    0x0017: "secp256r1", 0x0018: "secp384r1", 0x0019: "secp521r1", 0x001d: "x25519", 0x001e: "x448",
    0x0100: "ffdhe2048", 0x0101: "ffdhe3072", 0x0102: "ffdhe4096", 0x0103: "ffdhe6144", 0x0104: "ffdhe8192",
    0x11ec: "CurveSM2", 0x0a0a: "GREASE-0a0a", 0x1a1a: "GREASE-1a1a", 0x4588: "GREASE-e8a8-ish",
    0x2b8b: "GREASE-b8b8-ish", 0x6399: "GREASE-9999-ish", 0x0c0c: "GREASE-0c0c", 0x1d1d: "GREASE-1d1d",
    0x0808: "GREASE-0808", 0x0404: "GREASE-0404", 0x1212: "GREASE-1212", 0x1616: "GREASE-1616",
    0x11eb: "X25519Kyber768Draft00", 0x11ec: "X25519MLKEM768",
    0x6399 & 0xFFFF: "x25519mlkem768-ish",
}
EXTENSIONS = {
    0: "server_name", 1: "max_fragment_length", 5: "status_request", 10: "supported_groups", 11: "ec_point_formats",
    13: "signature_algorithms", 14: "use_srtp", 15: "heartbeat", 16: "alpn", 18: "sct", 21: "padding",
    22: "encrypt_then_mac", 23: "extended_master_secret", 24: "token_binding", 27: "compress_certificate",
    28: "record_size_limit", 29: "psk_key_exchange_modes", 30: "early_data", 31: "pre_shared_key",
    33: "transport_parameters", 34: "foreign_password", 35: "session_ticket", 41: "pre_shared_key",
    43: "supported_versions", 44: "cookie", 45: "psk_dhe_ke", 47: "certificate_authorities", 48: "oid_filters",
    49: "post_handshake_auth", 50: "signature_algorithms_cert", 51: "key_share", 52: "transparency_info",
    53: "connection_id", 55: "ech (encrypted_client_hello)", 57: "delegated_credentials", 58: "ech_is_greased?",
    13172: "next_protocol_negotiation", 0xfe0d: "ech (old)", 17513: "application_settings", 65037: "tls_exporter",
    65281: "renegotiation_info", 0x0a0a: "GREASE", 0x1a1a: "GREASE", 0x2a2a: "GREASE", 0x3a3a: "GREASE",
    0x4a4a: "GREASE", 0x5a5a: "GREASE", 0x6a6a: "GREASE", 0x7a7a: "GREASE", 0x8a8a: "GREASE", 0x9a9a: "GREASE",
    0xbaba: "GREASE", 0xcaca: "GREASE", 0xdada: "GREASE", 0xeaea: "GREASE", 0xfafa: "GREASE",
}
SIGNATURES = {
    0x0403: "ecdsa_secp256r1_sha256", 0x0503: "ecdsa_secp384r1_sha384", 0x0603: "ecdsa_secp521r1_sha512",
    0x0804: "rsa_pss_rsae_sha256", 0x0805: "rsa_pss_rsae_sha384", 0x0806: "rsa_pss_rsae_sha512",
    0x0401: "rsa_pkcs1_sha256", 0x0501: "rsa_pkcs1_sha384", 0x0601: "rsa_pkcs1_sha512",
    0x0201: "rsa_pkcs1_sha1", 0x0203: "ecdsa_sha1", 0x0807: "ed25519", 0x0808: "ed448",
    0x0809: "rsa_pss_pss_sha256", 0x080a: "rsa_pss_pss_sha384", 0x080b: "rsa_pss_pss_sha512",
    0x0303: "ecdsa_brainpoolP256r1tls13_sha256",
}


def grease(value):
    return (value & 0x0f0f) == 0x0a0a


def u16(data, at):
    return (data[at] << 8) | data[at + 1], at + 2


def dump(raw, label):
    print("=" * 78)
    print("%s: %d bytes" % (label, len(raw)))
    at = 0
    if raw[0] == 0x16:
        print("  record: TLS handshake, version 0x%04x, length %d" % ((raw[1] << 8) | raw[2], (raw[3] << 8) | raw[4]))
        at = 5
    if raw[at] == 0x01:
        length = (raw[at + 1] << 16) | (raw[at + 2] << 8) | raw[at + 3]
        at += 4
        print("  handshake: ClientHello, length %d" % length)
    version, at = u16(raw, at)
    print("  legacy_version: 0x%04x" % version)
    random = raw[at:at + 32]
    at += 32
    print("  random: %s" % random.hex())
    sid = raw[at]
    at += 1 + sid
    print("  session_id: %s (%d bytes)" % (raw[at - sid:at].hex(), sid))
    n, at = u16(raw, at)
    ciphers = []
    for _ in range(n // 2):
        value, at = u16(raw, at)
        ciphers.append(value)
    print("  cipher_suites (%d): %s" % (len(ciphers), ", ".join(CIPHERS.get(c, "0x%04x" % c) + ("-GREASE" if grease(c) else "") for c in ciphers)))
    n = raw[at]
    at += 1 + n
    print("  compression: %s" % ", ".join("%d" % b for b in raw[at - n:at]))
    if at >= len(raw):
        return
    n, at = u16(raw, at)
    print("  extensions (%d bytes)" % n)
    types = []
    while at < len(raw) - 3:
        etype, at = u16(raw, at)
        elen, at = u16(raw, at)
        body = raw[at:at + elen]
        at += elen
        types.append(etype)
        note = ""
        if etype == 0 and elen > 5:
            note = "server_name=" + body[5:].decode("latin-1", "replace")
        elif etype == 10:
            groups = []
            pos = 2
            while pos + 2 <= len(body):
                value = ((body[pos] << 8) | body[pos + 1])
                groups.append(value)
                pos += 2
            note = "groups=" + ",".join(("GREASE" if grease(g) else GROUPS.get(g, "0x%04x" % g)) for g in groups)
        elif etype == 13:
            algs = []
            pos = 2
            while pos + 2 <= len(body):
                algs.append((body[pos] << 8) | body[pos + 1])
                pos += 2
            note = "algorithms=" + ",".join(("GREASE" if grease(a) else SIGNATURES.get(a, "0x%04x" % a)) for a in algs)
        elif etype == 11:
            note = "formats=" + ",".join("%d" % b for b in body[1:])
        elif etype == 16:
            note = "alpn=" + ",".join(body[3 + i:3 + i + body[2 + i]].decode("latin-1") for i in [0])
            try:
                pos = 2
                names = []
                while pos < len(body):
                    size = body[pos]
                    names.append(body[pos + 1:pos + 1 + size].decode("latin-1"))
                    pos += 1 + size
                note = "alpn=" + ",".join(names)
            except Exception:
                pass
        elif etype == 43:
            note = "versions=" + ",".join("0x%04x" % ((body[i] << 8) | body[i + 1]) for i in range(1, len(body), 2))
        elif etype == 51:
            shares = []
            pos = 2
            while pos + 4 <= len(body):
                group = (body[pos] << 8) | body[pos + 1]
                size = (body[pos + 2] << 8) | body[pos + 3]
                shares.append("%s(%d bytes)" % ("GREASE" if grease(group) else GROUPS.get(group, "0x%04x" % group), size))
                pos += 4 + size
            note = "key_shares=" + ",".join(shares)
        elif etype in (27,):
            note = "compress_certificate algos=" + ",".join("0x%04x" % ((body[i] << 8) | body[i + 1]) for i in range(1, len(body), 2))
        elif etype in (5, 18):
            note = "status_request"
        elif etype == 21:
            note = "padding(%d)" % elen
        elif etype == 35:
            note = "session_ticket len=%d" % elen
        elif etype == 65281:
            note = "renegotiation_info=" + body.hex()
        elif etype in (0xfe0d,):
            note = "ECH len=%d type=0x%02x" % (elen, body[0] if elen else -1)
        elif etype in (29,):
            note = "psk_modes=" + body.hex()
        elif etype == 0x0a0a or grease(etype):
            note = "GREASE len=%d" % elen
        elif etype == 17513:
            note = "application_settings ALPN"
        print("    %-28s len %4d  %s" % (EXTENSIONS.get(etype, "0x%04x" % etype), elen, note))
    ja3_ciphers = "-".join("%04x" % c for c in ciphers if not grease(c))
    ja3_ext = "-".join("%04x" % t for t in types if not grease(t))
    print("  JA3 (no curves/points): %s,%s" % (ja3_ciphers, ja3_ext))
    print("  SHA256 of first 64 bytes (deterministic part): %s" % hashlib.sha256(raw[:64]).hexdigest()[:16])


for path in sys.argv[1:]:
    seen = 0
    for line in open(path, encoding="utf-8"):
        entry = json.loads(line)
        if entry.get("kind") != "clienthello":
            continue
        seen += 1
        if seen > 2:
            break
        dump(base64.b64decode(entry["b64"]), "%s #%d" % (os.path.basename(path), seen))
