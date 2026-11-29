#!/usr/bin/env python3
"""Talk to a running Splashdown started with SPLASHDOWN_AUTOMATION=<socket>.
Usage: bfauto.py <socket> '<json request>'   e.g. bfauto.py /tmp/x.sock '{"cmd":"state"}'"""
import json, socket, sys

def call(path, request):
    s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    s.settimeout(10)
    s.connect(path)
    s.sendall((json.dumps(request) + "\n").encode())
    data = b""
    while not data.endswith(b"\n"):
        chunk = s.recv(65536)
        if not chunk:
            break
        data += chunk
    s.close()
    return json.loads(data or b"{}")

if __name__ == "__main__":
    print(json.dumps(call(sys.argv[1], json.loads(sys.argv[2])), indent=1, ensure_ascii=False))
