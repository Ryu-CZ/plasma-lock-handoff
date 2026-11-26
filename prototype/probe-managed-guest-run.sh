#!/usr/bin/env bash
set -eu
umask 077
ulimit -c 0
if [[ $# != 1 ]]; then
    echo "Usage: $0 <private cache containing the prepared CachyOS guest images>" >&2
    exit 2
fi
cd "$1"
sock=$(mktemp -d)
trap 'rm -rf -- "$sock"' EXIT
d="$PWD/qemu/usr"
env LD_LIBRARY_PATH="$d/lib" QEMU_MODULE_DIR="$d/lib/qemu" timeout -k 5 240 \
    "$d/bin/qemu-system-x86_64" -L "$d/share/qemu" -accel kvm -machine q35 -cpu host \
    -m 6144 -smp 4 -device VGA -nic none -display none -no-reboot -snapshot \
    -smbios type=1,product=plasma-handoff-arch-guest \
    -drive file=arch-system.img,format=raw,if=virtio \
    -drive file=arch-probe.img,format=raw,if=virtio,readonly=on \
    -kernel arch-vmlinuz -append 'root=/dev/vda rootfstype=ext4 rootwait rw console=ttyS0 systemd.debug_shell=ttyS0 systemd.mask=serial-getty@ttyS0.service systemd.mask=systemd-firstboot.service' \
    -serial "unix:$sock/serial,server=on,wait=off" >arch-qemu.log 2>&1 &
vm=$!
trap 'kill "$vm" 2>/dev/null || :; wait "$vm" || :; rm -rf -- "$sock"' EXIT
python - "$sock/serial" >arch-serial.log 2>&1 <<'PY'
import re, socket, sys, time
s = socket.socket(socket.AF_UNIX)
deadline = time.monotonic() + 120
while True:
    try:
        s.connect(sys.argv[1])
        break
    except (FileNotFoundError, ConnectionRefusedError):
        if time.monotonic() >= deadline:
            raise
        time.sleep(.2)
s.settimeout(1)
pending = b''
next_check = 0
while time.monotonic() < deadline:
    try:
        out = s.recv(65536)
    except TimeoutError:
        out = b''
    if out:
        sys.stdout.buffer.write(out)
        sys.stdout.buffer.flush()
        pending = (pending + out)[-4000:]
        if b'\rBOOT_SERIAL_READY\r\n' in pending:
            break
    if time.monotonic() >= next_check:
        s.sendall(b'\necho BOOT_SERIAL_READY\n')
        next_check = time.monotonic() + 3
else:
    sys.exit("Guest serial shell not ready")
command = ('mkdir -p /opt/probe; mount -o ro /dev/vdb /opt/probe && '
           'timeout 70 bash /opt/probe/arch-guest-setup.sh; '
           'printf "\\nARCH_GUEST_RESULT=%s\\n" "$?"')
s.sendall((command + '\n').encode())
# The guest script has its own 70 s limit; give it a fresh budget after boot.
deadline = time.monotonic() + 90
pending = b''
while time.monotonic() < deadline:
    try:
        out = s.recv(65536)
    except TimeoutError:
        continue
    if not out:
        break
    sys.stdout.buffer.write(out)
    sys.stdout.buffer.flush()
    pending = (pending + out)[-4000:]
    for line in pending.replace(b'\r\n', b'\n').split(b'\n')[:-1]:
        match = re.fullmatch(rb'ARCH_GUEST_RESULT=([0-9]+)', line)
        if match:
            sys.exit(int(match[1]))
sys.exit("Guest result not received")
PY
