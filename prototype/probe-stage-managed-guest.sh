#!/usr/bin/env bash
set -euo pipefail
umask 077
if [[ $# != 2 ]]; then
    echo "Usage: $0 <private VM cache with QEMU and cached trust keyring> <isolated 6.8.3 build root>" >&2
    exit 2
fi
source_dir=$(cd "$(dirname -- "$0")" && pwd)
build=$(realpath "$2")
cd "$1"
test -d gnupg
mkdir -p arch-db
ln -sfn /var/lib/pacman/sync arch-db/sync
packages=(base linux-cachyos plasma-workspace plasma-desktop kwin mesa dbus-broker breeze konsole)
if [[ ${PROBE_DISPLAY_MANAGER:-0} == 1 ]]; then
    packages+=(plasma-login-manager layer-shell-qt)
fi
pacman --dbpath "$PWD/arch-db" -Sp --print-format '%n %v %s %l' "${packages[@]}" >arch-packages.list
# The guest takes whatever the host's sync database currently resolves, so
# rebuild the probe binaries against the matching Qt before staging.
kernel=$(awk '$1 == "linux-cachyos" { print $2 }' arch-packages.list)
if [[ -z $kernel ]]; then
    echo 'linux-cachyos did not resolve from the host sync database' >&2
    exit 1
fi
echo "Guest kernel: linux-cachyos $kernel"
mkdir -p arch-download
root=$(mktemp -d "$PWD/arch-root.XXXXXX")
# Packages can install read-only directories; make the tree removable first.
trap 'chmod -R u+rwX -- "$root" 2>/dev/null; rm -rf -- "$root" || echo "Could not remove $root" >&2' EXIT
echo "Root staging: $root"
while read -r name version size url; do
    case "$url" in
        file://*) pkg=${url#file://};;
        https://*)
            pkg="$PWD/arch-download/${url##*/}"
            if [[ ! -f "$pkg" || ! -f "$pkg.sig" ]]; then
                curl -fsSL --retry 2 --max-time 60 "$url" -o "$pkg"
                curl -fsSL --retry 2 --max-time 30 "$url.sig" -o "$pkg.sig"
            fi;;
        *) echo "Unsupported package URL for $name" >&2; exit 1;;
    esac
    gpg --homedir "$PWD/gnupg" --batch --no-auto-key-retrieve --status-fd 1 \
        --verify "$pkg.sig" "$pkg" 2>arch-gpg.log | grep -E '^\[GNUPG:\] TRUST_(FULLY|ULTIMATE)' >/dev/null || {
        printf 'Package signature verification failed: %s %s\n' "$name" "$version" >&2
        tail -8 arch-gpg.log >&2
        exit 1
    }
    printf '%s\n' "$pkg"
done <arch-packages.list >arch-verified.list
fakeroot bash -ec '
    while IFS= read -r pkg; do
        bsdtar -xpf "$pkg" -C "$1" --exclude .PKGINFO --exclude .BUILDINFO --exclude .MTREE --exclude .INSTALL
    done <arch-verified.list
    mkdir -p "$1"/{dev,proc,sys,run,tmp,home,root}
    chmod 1777 "$1/tmp"
    chmod 0700 "$1/root"
    truncate -s 10G arch-system.img
    mkfs.ext4 -q -F -d "$1" arch-system.img
' bash "$root"
vmlinuz="$root/usr/lib/modules/$kernel-cachyos/vmlinuz"
if [[ ! -f $vmlinuz ]]; then
    echo "Missing guest kernel image: ${vmlinuz#"$root"}" >&2
    exit 1
fi
cp "$vmlinuz" arch-vmlinuz
mkdir -p arch-probe/{bin,lib,share}
cp -L "$build/kwin-build/bin/"{kwin_wayland,kwin_wayland_wrapper} "$build/plasma-workspace-build/bin/plasmashell" arch-probe/bin/
cp -L "$build/kwin-build/bin/libkwin.so.6" "$build/plasma-workspace-build/bin/libkworkspace6.so.6" \
    "$build/locker-prefix/lib/libKScreenLocker.so.6" arch-probe/lib/
cp -r "$build/locker-prefix/lib/libexec" arch-probe/lib/
cp -r "$build/wallpaper-data/plasma" arch-probe/share/
c++ -std=c++20 -Wall -Wextra -Werror "$source_dir/managed-identity.cpp" "$source_dir/probe-managed-identity.cpp" \
    -o arch-probe/resolver $(pkg-config --cflags --libs libsystemd wayland-client)
cp "$source_dir/probe-managed-guest-session.sh" arch-probe/arch-guest-setup.sh
if [[ ${PROBE_SYSTEM_BUS_LOSS:-0} == 1 ]]; then
    touch arch-probe/test-system-bus-loss
else
    rm -f arch-probe/test-system-bus-loss
fi
if [[ ${PROBE_LOOKUP_RACE:-0} == 1 ]]; then
    touch arch-probe/test-lookup-race
else
    rm -f arch-probe/test-lookup-race
fi
if [[ ${PROBE_LOCKED_REVOCATION:-0} == 1 ]]; then
    touch arch-probe/test-locked-revocation
else
    rm -f arch-probe/test-locked-revocation
fi
if [[ ${PROBE_SUBSCRIBE_RACE:-0} == 1 ]]; then
    touch arch-probe/test-subscribe-race
else
    rm -f arch-probe/test-subscribe-race
fi
if [[ ${PROBE_PUBLISH_RETRY:-0} == 1 ]]; then
    touch arch-probe/test-publish-retry
else
    rm -f arch-probe/test-publish-retry
fi
rm -f arch-probe/test-display-manager{,-black,-ungated}
if [[ ${PROBE_DISPLAY_MANAGER:-0} == 1 ]]; then
    touch arch-probe/test-display-manager
    case ${PROBE_DISPLAY_MANAGER_MODE:-valid} in
        valid) ;;
        black|ungated) touch "arch-probe/test-display-manager-$PROBE_DISPLAY_MANAGER_MODE" ;;
        *) echo 'Expected display-manager mode valid, black, or ungated' >&2; exit 2 ;;
    esac
fi
truncate -s 768M arch-probe.img
mkfs.ext4 -q -F -d arch-probe arch-probe.img
echo ARCH_IMAGE_READY
