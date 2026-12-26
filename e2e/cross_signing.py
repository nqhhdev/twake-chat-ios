"""Gives the signed-in user a cross-signing identity, so that each new device of the tests is an unverified one.

The private keys are thrown away. Plain Ed25519 (RFC 8032): the Docker setup has no crypto package on the host.
"""
import base64
import hashlib
import json
import os
import sys
import urllib.request

P = 2**255 - 19
L = 2**252 + 27742317777372353535851937790883648493
D = -121665 * pow(121666, -1, P) % P


def add(a, b):
    e = (a[1] - a[0]) * (b[1] - b[0]) % P
    f = (a[1] + a[0]) * (b[1] + b[0]) % P
    g = 2 * a[3] * b[3] * D % P
    h = 2 * a[2] * b[2] % P
    x, y, z, t = f - e, h - g, h + g, f + e
    return (x * y % P, z * t % P, y * z % P, x * t % P)


def times(n, point):
    total = (0, 1, 1, 0)
    while n:
        if n & 1:
            total = add(total, point)
        point, n = add(point, point), n >> 1
    return total


def encode(point):
    inverse = pow(point[2], -1, P)
    x, y = point[0] * inverse % P, point[1] * inverse % P
    return (y | (x & 1) << 255).to_bytes(32, "little")


def base_point():
    y = 4 * pow(5, -1, P) % P
    square = (y * y - 1) * pow(D * y * y + 1, -1, P) % P
    x = pow(square, (P + 3) // 8, P)
    if (x * x - square) % P:
        x = x * pow(2, (P - 1) // 4, P) % P
    if x & 1:
        x = P - x
    return (x, y, 1, x * y % P)


B = base_point()


def unpadded(data):
    return base64.b64encode(data).decode().rstrip("=")


class Key:
    def __init__(self):
        digest = hashlib.sha512(os.urandom(32)).digest()
        self.scalar = int.from_bytes(digest[:32], "little") & ((1 << 254) - 8) | 1 << 254
        self.prefix = digest[32:]
        self.public = encode(times(self.scalar, B))

    def sign(self, message):
        r = int.from_bytes(hashlib.sha512(self.prefix + message).digest(), "little") % L
        commitment = encode(times(r, B))
        challenge = int.from_bytes(hashlib.sha512(commitment + self.public + message).digest(), "little")
        return commitment + ((r + challenge * self.scalar) % L).to_bytes(32, "little")


def main(homeserver, token, user):
    def post(path, body):
        request = urllib.request.Request(
            f"{homeserver}/_matrix/client/v3{path}",
            json.dumps(body).encode(),
            {"Content-Type": "application/json", "Authorization": f"Bearer {token}"},
        )
        with urllib.request.urlopen(request) as response:
            return json.load(response)

    if user in post("/keys/query", {"device_keys": {user: []}}).get("master_keys", {}):
        return

    master = Key()
    master_id = f"ed25519:{unpadded(master.public)}"

    def described(usage, key):
        public = unpadded(key.public)
        return {"user_id": user, "usage": [usage], "keys": {f"ed25519:{public}": public}}

    upload = {"master_key": described("master", master)}
    for usage in ("self_signing", "user_signing"):
        content = described(usage, Key())
        canonical = json.dumps(content, sort_keys=True, separators=(",", ":")).encode()
        content["signatures"] = {user: {master_id: unpadded(master.sign(canonical))}}
        upload[f"{usage}_key"] = content
    post("/keys/device_signing/upload", upload)


if __name__ == "__main__":
    main(*sys.argv[1:])
