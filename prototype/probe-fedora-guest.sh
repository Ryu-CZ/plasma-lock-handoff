#!/usr/bin/env bash
set -euo pipefail
umask 077
ulimit -c 0
if [[ $# != 1 ]]; then
    echo "Usage: $0 <VM cache directory with verified Fedora ISO and relocated QEMU>" >&2
    exit 2
fi
source_dir=$(cd "$(dirname -- "$0")" && pwd)
cd "$1"
mkdir -p guest
cc -std=gnu17 -Wall -Wextra -Werror "$source_dir/probe-managed-peer.c" \
    -o guest/peer $(pkg-config --cflags --libs libsystemd wayland-client)
c++ -std=c++20 -Wall -Wextra -Werror "$source_dir/managed-identity.cpp" \
    "$source_dir/probe-managed-identity.cpp" -o guest/resolver $(pkg-config --cflags --libs libsystemd wayland-client)
cp "$source_dir/probe-managed-restart.sh" guest/restart.sh
iso=Fedora-KDE-Desktop-Live-45-1.4.x86_64.iso
[[ -f "$iso" ]]
printf '%s  %s\n' 79703d9f3b21a4f7873f2874ec129d6511cb00a08532d8f9b36daacaa96e97a5 "$iso" | sha256sum -c
bsdtar -xf "$iso" boot/x86_64/loader/linux boot/x86_64/loader/initrd
run=$(mktemp -d)
trap 'rm -rf -- "$run"' EXIT
d="$PWD/qemu/usr"
env LD_LIBRARY_PATH="$d/lib" QEMU_MODULE_DIR="$d/lib/qemu" timeout -k 10 240 \
    "$d/bin/qemu-system-x86_64" -L "$d/share/qemu" -accel kvm -machine q35 \
    -cpu host -m 6144 -smp 4 -device VGA -nic none -display none -no-reboot \
    -smbios type=1,product=plasma-handoff-guest \
    -drive "file=$iso,media=cdrom,readonly=on" \
    -drive "file=fat:ro:$PWD/guest,format=raw,if=virtio,readonly=on" \
    -kernel boot/x86_64/loader/linux -initrd boot/x86_64/loader/initrd \
    -append 'root=live:CDLABEL=Fedora-KDE-Live-45 rd.live.image systemd.debug_shell=ttyS0' \
    -serial "unix:$run/serial,server=on,wait=off" >qemu-boot.log 2>&1 &
vm=$!
trap 'kill "$vm" 2>/dev/null || :; wait "$vm" || :; rm -rf -- "$run"' EXIT
python - "$run/serial" >guest-serial.log 2>&1 <<'PY'
import socket, sys, time
p = sys.argv[1]
s = socket.socket(socket.AF_UNIX)
deadline = time.monotonic() + 160
while True:
    try:
        s.connect(p)
        break
    except (FileNotFoundError, ConnectionRefusedError):
        if time.monotonic() >= deadline:
            raise
        time.sleep(.2)
s.settimeout(1)
ready = b''
while time.monotonic() < deadline:
    s.sendall(b'\necho BOOT_SERIAL_READY\n')
    try:
        out = s.recv(65536)
    except TimeoutError:
        continue
    sys.stdout.buffer.write(out)
    sys.stdout.buffer.flush()
    ready = (ready + out)[-4000:]
    if b'\rBOOT_SERIAL_READY\r\n' in ready:
        break
else:
    sys.exit("Guest serial shell not ready")
s.sendall(b'stty -echo\n')
command = (
    'mkdir -p /mnt/probe; mount -o ro /dev/vda1 /mnt/probe && '
    'u=$(id -u liveuser) && '
    'for i in $(seq 1 100); do '
    'runuser -u liveuser -- env XDG_RUNTIME_DIR=/run/user/$u systemctl --user is-active --quiet plasma-plasmashell.service && break; sleep 1; done && '
    'session=$(loginctl show-user "$u" -p Display --value) && '
    'type=$(loginctl show-session "$session" -p Type --value) && echo "Session type: $type" && test "$type" = wayland && '
    'rpm -q plasma-workspace kwin systemd dbus-broker && '
    'runuser -u liveuser -- env XDG_RUNTIME_DIR=/run/user/$u bash /mnt/probe/restart.sh; '
    'printf "\\nGUEST_RESULT=%s\\n" "$?"'
)
s.sendall((command + '\n').encode())
pending = b''
deadline = time.monotonic() + 125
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
        if line.startswith(b'GUEST_RESULT='):
            sys.exit(int(line.split(b'=')[1]))
sys.exit("Guest result not received")
PY
