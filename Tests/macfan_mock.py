import fcntl, mmap, os, signal, struct, subprocess, time
from pathlib import Path

exe = "target/debug/macmeter-macfan"
token = "0" * 32
layout = struct.Struct("iiiifffii")
Path("mock.bin").write_bytes(bytes(layout.size))
with open("mock.bin", "r+b") as file:
    state = mmap.mmap(file.fileno(), layout.size)

def read():
    return layout.unpack(state)

def begin(reject=0, fault=0, mode=3):
    state[:] = layout.pack(0, 0, mode, 3, 0, 0, 65, reject, fault)
    lease = open("mock-"+token, "w")
    fcntl.flock(lease, fcntl.LOCK_EX)
    return lease, subprocess.Popen([exe, "curve", token, "TCMb", "2", "50", "80", "5"])

def until(check):
    deadline = time.monotonic() + 6
    while not check(read()):
        assert runner.poll() is None, runner.returncode
        assert time.monotonic() < deadline, read()
        time.sleep(.025)

def restored():
    assert read()[1:6] == (0, 3, 3, 0, 0), read()

lease, runner = begin(mode=1)
assert runner.wait(timeout=3) == 1 and read()[0] == 0
lease.close()
lease, runner = begin(reject=1)
until(lambda s: s[1] == 1)
lease.close()
assert runner.wait(timeout=3) == 0
restored()
lease, runner = begin(reject=1)
until(lambda s: s[5] > 0)
assert read()[1:4] == (1, 1, 1) and abs(read()[5]-3998.125) < 1, read()
assert subprocess.run([exe, "restore"]).returncode == 7
os.kill(read()[0], signal.SIGKILL)
assert runner.wait(timeout=4) == 1
lease.close()
restored()
lease, runner = begin()
until(lambda s: s[5] > 0)
struct.pack_into("f", state, 24, 95)
assert runner.wait(timeout=4) == 1
lease.close()
restored()
lease, runner = begin(fault=1)
until(lambda s: s[5] > 0)
lease.close()
assert runner.wait(timeout=5) == 3
struct.pack_into("i", state, 32, 0)
assert subprocess.run([exe, "restore"]).returncode == 0
restored()
print("MacFanControl mock passed: external owner, cancel during unlock, 0 RPM start, SIGKILL, high temperature, recovery failure and retry")
lease, runner = begin()
until(lambda s: s[5] > 0)
struct.pack_into("f", state, 24, 48)
until(lambda s: s[1:6] == (0, 3, 3, 0, 0))
struct.pack_into("f", state, 24, 65)
until(lambda s: s[5] > 0)
lease.close()
assert runner.wait(timeout=4) == 0
restored()
print("Below-threshold release, re-acquisition and app lock release passed")

# Keep the same session and lease across each return to standby.
def check_rearm():
    until(lambda s: s[1:6] == (0, 3, 3, 0, 0) and s[8] == 0)
    struct.pack_into("f", state, 24, 65)
    until(lambda s: s[2:4] == (1, 1) and min(s[4:6]) > 0)
    lease.close()
    assert runner.wait(timeout=4) == 0
    restored()

lease, runner = begin()
until(lambda s: s[5] > 0)
struct.pack_into("i", state, 32, 2)  # Fail the first mode read after release.
struct.pack_into("f", state, 24, 50)
check_rearm()
print("Curve re-armed after a transient mode read failure")

lease, runner = begin(reject=1)
until(lambda s: s[1] == 1)  # Still waiting for the diagnostic unlock.
struct.pack_into("f", state, 24, 50)
check_rearm()
print("Curve re-armed after cooling during acquisition")

lease, runner = begin(fault=1)
until(lambda s: s[5] > 0)
struct.pack_into("f", state, 24, 50)
assert runner.wait(timeout=5) == 3
lease.close()
struct.pack_into("i", state, 32, 0)
assert subprocess.run([exe, "restore"]).returncode == 0
restored()
print("Persistent release failure still stops the curve")

def manual(targets):
    state[:] = layout.pack(0, 0, 3, 3, 0, 0, 65, 1, 0)
    f = open("mock-"+token, "w+b", buffering=0)
    fcntl.flock(f, fcntl.LOCK_EX)
    os.pwrite(f.fileno(), struct.pack(">HH", *targets), 0)
    return f, subprocess.Popen([exe, "manual", token, "TCMb", "2"])

lease, runner = manual([100, 0])
assert runner.wait(timeout=3) == 1 and read()[0] == 0
lease.close()
lease, runner = manual([3000, 0])
until(lambda s: s[1:6] == (1, 1, 3, 3000, 0))
os.pwrite(lease.fileno(), struct.pack(">HH", 4500, 4200), 0)
until(lambda s: s[1:6] == (1, 1, 1, 4500, 4200))
os.pwrite(lease.fileno(), struct.pack(">HH", 0, 4200), 0)
until(lambda s: s[1:6] == (1, 3, 1, 0, 4200))
lease.close()
assert runner.wait(timeout=4) == 0
restored()
print("Manual control: limit guard, stopped start, adjust, independent release, exit passed")
