"""proxy-fd-test.py PROXY_PY SCRATCH_DIR: regression test for file-descriptor exhaustion.

Runs the generated proxy with a 40-descriptor limit, holds idle connections until descriptors run
out, and checks that an allowlisted host is then answered 503 (logged as "allowlist unreadable"),
never "not in allowlist". Exit 0 on success, 1 on failure. Linux or macOS, no network needed.
"""
import os
import resource
import socket
import subprocess
import sys
import time

proxy_py, scratch = sys.argv[1], sys.argv[2]
os.makedirs(scratch, exist_ok=True)
allow = os.path.join(scratch, "allowlist.txt")
log = os.path.join(scratch, "proxy.log")
with open(allow, "w") as f:
    f.write("localhost\n")   # allowed, resolves to loopback only: a fast 403 while descriptors last
open(log, "w").close()

s = socket.socket()
s.bind(("127.0.0.1", 0))
port = s.getsockname()[1]
s.close()


def limit():
    resource.setrlimit(resource.RLIMIT_NOFILE, (40, 40))


proc = subprocess.Popen(
    [sys.executable, "-I", "-S", proxy_py, "--port", str(port), "--allow", allow,
     "--allow", os.path.join(scratch, "allowlist.extra.txt"), "--log", log],
    preexec_fn=limit, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)


def probe():
    """One CONNECT for the allowlisted host; returns the status line, or '' on no answer."""
    c = socket.socket()
    c.settimeout(2.5)
    try:
        c.connect(("127.0.0.1", port))
        c.sendall(b"CONNECT localhost:443 HTTP/1.1\r\nHost: localhost:443\r\n\r\n")
        return c.recv(200).decode("latin-1").split("\r\n", 1)[0]
    except OSError:
        return ""
    finally:
        c.close()


idle, seen = [], []
try:
    for _ in range(100):
        if probe():
            break
        time.sleep(0.1)
    else:
        print("proxy did not start")
        sys.exit(1)
    for _ in range(45):
        c = socket.socket()
        c.connect(("127.0.0.1", port))   # idle: the proxy holds a descriptor waiting for the request line
        idle.append(c)
        time.sleep(0.05)
        status = probe()
        seen.append(status)
        if "503" in status:
            break
finally:
    for c in idle:
        c.close()
    proc.terminate()
    proc.wait(timeout=10)

text = open(log).read()
ok = (any("503" in x for x in seen)
      and "allowlist unreadable" in text
      and "not in allowlist: localhost" not in text
      and "open files limit 40" in text)
print("statuses: " + ", ".join(sorted(set(x or "no answer" for x in seen))))
print("log FAIL lines: %d, wrong 'not in allowlist' lines: %d"
      % (text.count("allowlist unreadable"), text.count("not in allowlist: localhost")))
sys.exit(0 if ok else 1)
