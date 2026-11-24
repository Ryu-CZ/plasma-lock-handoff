// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once

#include <array>
#include <cstdint>
#include <memory>
#include <optional>
#include <string>

namespace ManagedIdentity
{
struct Process {
    std::shared_ptr<const int> pidfd;
    uint32_t pid = 0;

    static std::optional<Process> fromUnixSocket(int fd);
    bool live() const;
};

struct Service {
    std::string owner;
    Process process;
    std::string unit;
    std::array<uint8_t, 16> invocation;
    uint32_t mainPid;

    bool sameIdentity(const Service &other) const;
};

struct Snapshot {
    std::string userBusId;
    std::string systemBusId;
    Service systemManager;
    Service userManager;
    Service shell;
    Service compositor;
    Service wrapper;
};

// Bounded blocking worker operation. Do not call from a GUI/event-loop thread.
// It establishes a snapshot, not continuing authority.
std::optional<Snapshot> resolve(const std::string &userBusAddress);
}
