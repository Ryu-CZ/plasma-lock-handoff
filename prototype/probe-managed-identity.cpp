// SPDX-License-Identifier: GPL-2.0-or-later
#include "managed-identity.h"

#include <cstdio>
#include <cstdlib>
#include <string_view>
#include <wayland-client.h>

int main(int argc, char **argv)
{
    const char *bus = std::getenv("DBUS_SESSION_BUS_ADDRESS");
    if (!bus || argc != 2) {
        std::fputs("Usage: DBUS_SESSION_BUS_ADDRESS=… probe-managed-identity --resolve|--expect-denied\n", stderr);
        return 2;
    }
    const std::string_view mode(argv[1]);
    const auto snapshot = ManagedIdentity::resolve(bus);
    if (mode == "--expect-denied") {
        return snapshot ? 1 : 0;
    }
    if (mode != "--resolve") {
        return 2;
    }
    if (!snapshot) {
        std::fputs("Managed identity resolution failed\n", stderr);
        return 1;
    }
    auto *display = wl_display_connect(nullptr);
    if (!display) {
        return 1;
    }
    const auto peer = ManagedIdentity::Process::fromUnixSocket(wl_display_get_fd(display));
    wl_display_disconnect(display);
    if (!peer || !peer->live() || !snapshot->wrapper.process.live() || peer->pid != snapshot->wrapper.process.pid) {
        return 1;
    }
    std::printf("Resolver verified shell %u, compositor %u and socket peer %u\n",
                snapshot->shell.process.pid, snapshot->compositor.process.pid, peer->pid);
}
