"""Exercise the CI readiness probe against a reset followed by HTTP 200."""
import shlex
import socket
import struct
import subprocess
import threading
from pathlib import Path


def serve(listener):
    with listener.accept()[0] as first:
        first.setsockopt(socket.SOL_SOCKET, socket.SO_LINGER, struct.pack("ii", 1, 0))
    with listener.accept()[0] as second:
        second.recv(4096)
        second.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")


probe = next(line for line in Path(".github/smoke.sh").read_text().splitlines()
             if line.startswith("curl "))
with socket.socket() as server:
    server.bind(("127.0.0.1", 0))
    server.listen()
    threading.Thread(target=serve, args=(server,), daemon=True).start()
    args = shlex.split(probe.split(">")[0].replace(":8188/", f":{server.getsockname()[1]}/"))
    subprocess.run(args, check=True, timeout=15)
print("Readiness recovered after TCP reset")
