// SPDX-License-Identifier: GPL-2.0-or-later
#include "managed-identity.h"

#include <algorithm>
#include <charconv>
#include <chrono>
#include <cstdio>
#include <fcntl.h>
#include <poll.h>
#include <string_view>
#include <sys/socket.h>
#include <unistd.h>
#include <systemd/sd-bus.h>

namespace ManagedIdentity
{
namespace
{
using namespace std::chrono_literals;
using Clock = std::chrono::steady_clock;
using Bus = std::unique_ptr<sd_bus, decltype(&sd_bus_unref)>;
using Message = std::unique_ptr<sd_bus_message, decltype(&sd_bus_message_unref)>;
constexpr auto driver = "org.freedesktop.DBus";
constexpr auto driverPath = "/org/freedesktop/DBus";
constexpr auto systemd = "org.freedesktop.systemd1";
constexpr auto managerPath = "/org/freedesktop/systemd1";
constexpr auto managerInterface = "org.freedesktop.systemd1.Manager";

std::optional<uint32_t> livePid(int fd)
{
    pollfd watched{fd, POLLIN, 0};
    if (fd < 0 || poll(&watched, 1, 0) != 0) {
        return {};
    }
    char path[64];
    std::snprintf(path, sizeof(path), "/proc/self/fdinfo/%d", fd);
    const auto closeFile = [](FILE *file) { std::fclose(file); };
    std::unique_ptr<FILE, decltype(closeFile)> file(std::fopen(path, "re"), closeFile);
    if (!file) {
        return {};
    }
    char line[128];
    while (std::fgets(line, sizeof(line), file.get())) {
        std::string_view field(line);
        if (field.starts_with("Pid:\t")) {
            uint32_t pid = 0;
            const auto result = std::from_chars(field.data() + 5, field.data() + field.size(), pid);
            if (result.ec == std::errc() && pid && result.ptr != field.data() + field.size() && *result.ptr == '\n'
                && poll(&watched, 1, 0) == 0) {
                return pid;
            }
            return {};
        }
    }
    return {};
}

std::optional<Process> takeProcess(int fd)
{
    if (fd < 0) {
        return {};
    }
    auto owned = std::shared_ptr<const int>(new int(fd), [](const int *value) {
        close(*value);
        delete value;
    });
    const auto pid = livePid(fd);
    if (!pid) {
        return {};
    }
    return Process{std::move(owned), *pid};
}

Bus connect(const std::string &address)
{
    sd_bus *raw = nullptr;
    if (sd_bus_new(&raw) < 0) {
        return Bus(nullptr, sd_bus_unref);
    }
    Bus bus(raw, sd_bus_unref);
    if (address.empty() || sd_bus_set_address(raw, address.c_str()) < 0 || sd_bus_set_bus_client(raw, 1) < 0
        || sd_bus_set_method_call_timeout(raw, 1500 * 1000) < 0
        || sd_bus_negotiate_fds(raw, 1) < 0 || sd_bus_start(raw) < 0) {
        bus.reset();
    }
    return bus;
}

class Queries
{
public:
    template<typename... Args>
    Message call(sd_bus *bus, const char *owner, const char *path, const char *interface, const char *member,
                 const char *types, Args... args) const
    {
        sd_bus_message *raw = nullptr;
        if (sd_bus_message_new_method_call(bus, &raw, owner, path, interface, member) < 0) {
            return Message(nullptr, sd_bus_message_unref);
        }
        Message request(raw, sd_bus_message_unref);
        const auto timeout = std::chrono::duration_cast<std::chrono::microseconds>(m_deadline - Clock::now());
        if (timeout.count() <= 0 || sd_bus_message_set_auto_start(raw, 0) < 0 || sd_bus_message_append(raw, types, args...) < 0) {
            return Message(nullptr, sd_bus_message_unref);
        }
        sd_bus_message *reply = nullptr;
        if (sd_bus_call(bus, raw, timeout.count(), nullptr, &reply) < 0) {
            return Message(nullptr, sd_bus_message_unref);
        }
        Message result(reply, sd_bus_message_unref);
        const char *sender = sd_bus_message_get_sender(reply);
        if (!sender || std::string_view(sender) != owner) {
            result.reset();
        }
        return result;
    }

    std::string owner(sd_bus *bus, const char *name) const
    {
        const auto reply = call(bus, driver, driverPath, driver, "GetNameOwner", "s", name);
        const char *unique;
        return reply && sd_bus_message_read(reply.get(), "s", &unique) > 0 && unique[0] == ':' ? unique : "";
    }

    std::string id(sd_bus *bus) const
    {
        const auto reply = call(bus, driver, driverPath, driver, "GetId", "");
        const char *value;
        return reply && sd_bus_message_read(reply.get(), "s", &value) > 0 ? value : "";
    }

    std::optional<Process> process(sd_bus *bus, const std::string &owner, uint32_t uid) const
    {
        auto reply = call(bus, driver, driverPath, driver, "GetConnectionCredentials", "s", owner.c_str());
        if (!reply || sd_bus_message_enter_container(reply.get(), 'a', "{sv}") <= 0) {
            return {};
        }
        uint32_t reportedPid = 0;
        uint32_t reportedUid = UINT32_MAX;
        int fd = -1;
        int next;
        while ((next = sd_bus_message_enter_container(reply.get(), 'e', "sv")) > 0) {
            const char *key;
            if (sd_bus_message_read(reply.get(), "s", &key) <= 0) {
                return {};
            }
            const std::string_view field(key);
            int parsed;
            if (field == "ProcessID") {
                parsed = sd_bus_message_read(reply.get(), "v", "u", &reportedPid);
            } else if (field == "UnixUserID") {
                parsed = sd_bus_message_read(reply.get(), "v", "u", &reportedUid);
            } else if (field == "ProcessFD") {
                parsed = sd_bus_message_read(reply.get(), "v", "h", &fd);
            } else {
                parsed = sd_bus_message_skip(reply.get(), "v");
            }
            if (parsed <= 0 || sd_bus_message_exit_container(reply.get()) < 0) {
                return {};
            }
        }
        if (next < 0 || fd < 0 || reportedUid != uid) {
            return {};
        }
        auto process = takeProcess(fcntl(fd, F_DUPFD_CLOEXEC, 3));
        if (!process || process->pid != reportedPid) {
            return {};
        }
        return process;
    }

    std::optional<Service> service(sd_bus *authority, const std::string &manager, std::string owner,
                                   Process process, std::string_view expectedUnit, bool requireMain) const
    {
        if (!process.live()) {
            return {};
        }
        const auto unitReply = call(authority, manager.c_str(), managerPath, managerInterface,
                                    "GetUnitByPIDFD", "h", *process.pidfd);
        const char *path;
        const char *name;
        const void *bytes;
        size_t size;
        if (!unitReply || sd_bus_message_read(unitReply.get(), "os", &path, &name) <= 0 || name != expectedUnit
            || sd_bus_message_read_array(unitReply.get(), 'y', &bytes, &size) <= 0 || size != 16) {
            return {};
        }
        const auto property = [&](const char *interface, const char *name) {
            return call(authority, manager.c_str(), path, "org.freedesktop.DBus.Properties", "Get", "ss", interface, name);
        };
        Service result{std::move(owner), process, name, {}, 0};
        std::copy_n(static_cast<const uint8_t *>(bytes), 16, result.invocation.begin());
        const auto state = property("org.freedesktop.systemd1.Unit", "ActiveState");
        const auto main = property("org.freedesktop.systemd1.Service", "MainPID");
        const auto invocation = property("org.freedesktop.systemd1.Unit", "InvocationID");
        const char *activeState;
        if (!state || sd_bus_message_read(state.get(), "v", "s", &activeState) <= 0 || std::string_view(activeState) != "active"
            || !main || sd_bus_message_read(main.get(), "v", "u", &result.mainPid) <= 0 || !result.mainPid
            || (requireMain && result.mainPid != process.pid)
            || !invocation || sd_bus_message_enter_container(invocation.get(), 'v', "ay") <= 0
            || sd_bus_message_read_array(invocation.get(), 'y', &bytes, &size) <= 0 || size != result.invocation.size()
            || !std::equal(result.invocation.begin(), result.invocation.end(), static_cast<const uint8_t *>(bytes))
            || result.invocation == std::array<uint8_t, 16>{} || !process.live()) {
            return {};
        }
        return result;
    }

private:
    const Clock::time_point m_deadline = Clock::now() + 1500ms;
};
}

std::optional<Process> Process::fromUnixSocket(int fd)
{
    int pidfd = -1;
    socklen_t size = sizeof(pidfd);
    if (getsockopt(fd, SOL_SOCKET, SO_PEERPIDFD, &pidfd, &size) < 0) {
        return {};
    }
    return takeProcess(pidfd);
}

bool Process::live() const
{
    return pidfd && livePid(*pidfd) == pid;
}

bool Service::sameIdentity(const Service &other) const
{
    return owner == other.owner && process.pid == other.process.pid && unit == other.unit
        && invocation == other.invocation && mainPid == other.mainPid && process.live() && other.process.live();
}

std::optional<Snapshot> resolve(const std::string &userBusAddress)
{
    const auto uid = getuid();
    const auto expectedBus = "unix:path=/run/user/" + std::to_string(uid) + "/bus";
    if (userBusAddress != expectedBus) {
        return {};
    }
    auto system = connect("unix:path=/run/dbus/system_bus_socket");
    auto user = connect(expectedBus);
    if (!system || !user) {
        return {};
    }
    // On the supported socket-activated path the listening socket was made
    // by the corresponding systemd manager, not by the broker.
    const auto systemPeer = Process::fromUnixSocket(sd_bus_get_fd(system.get()));
    const auto userPeer = Process::fromUnixSocket(sd_bus_get_fd(user.get()));
    if (!systemPeer || systemPeer->pid != 1 || !userPeer) {
        return {};
    }
    Queries query;
    const auto systemId = query.id(system.get());
    const auto userId = query.id(user.get());
    const auto rootName = query.owner(system.get(), systemd);
    const auto managerName = query.owner(user.get(), systemd);
    const auto shellName = query.owner(user.get(), "org.kde.plasmashell");
    const auto compositorName = query.owner(user.get(), "org.kde.KWin");
    const auto wrapperName = query.owner(user.get(), "org.kde.KWinWrapper");
    if (systemId.empty() || userId.empty() || rootName.empty() || managerName.empty()
        || shellName.empty() || compositorName.empty() || wrapperName.empty()) {
        return {};
    }
    const auto root = query.process(system.get(), rootName, 0);
    const auto manager = query.process(user.get(), managerName, getuid());
    if (!root || root->pid != systemPeer->pid || !manager || manager->pid != userPeer->pid
        || !systemPeer->live() || !userPeer->live()) {
        return {};
    }
    const auto anchored = query.service(system.get(), rootName, managerName, *manager,
                                        "user@" + std::to_string(getuid()) + ".service", true);
    if (!anchored) {
        return {};
    }
    const auto shell = query.process(user.get(), shellName, getuid());
    const auto compositor = query.process(user.get(), compositorName, getuid());
    const auto wrapper = query.process(user.get(), wrapperName, getuid());
    if (!shell || !compositor || !wrapper || wrapper->pid == compositor->pid) {
        return {};
    }
    const auto s = query.service(user.get(), managerName, shellName, *shell, "plasma-plasmashell.service", true);
    const auto c = query.service(user.get(), managerName, compositorName, *compositor, "plasma-kwin_wayland.service", false);
    const auto w = query.service(user.get(), managerName, wrapperName, *wrapper, "plasma-kwin_wayland.service", true);
    if (!s || !c || !w || c->invocation != w->invocation || c->mainPid != w->mainPid
        || query.owner(system.get(), systemd) != rootName || query.owner(user.get(), systemd) != managerName
        || query.owner(user.get(), "org.kde.plasmashell") != shellName || query.owner(user.get(), "org.kde.KWin") != compositorName
        || query.owner(user.get(), "org.kde.KWinWrapper") != wrapperName
        || !systemPeer->live() || !userPeer->live()
        || !root->live() || !manager->live() || !shell->live() || !compositor->live() || !wrapper->live()) {
        return {};
    }
    return Snapshot{userId, systemId, Service{rootName, *root, {}, {}, 1}, *anchored, *s, *c, *w};
}
}
