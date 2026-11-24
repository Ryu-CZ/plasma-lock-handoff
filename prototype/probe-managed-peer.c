/* Read-only probe: bus owner -> authenticated process FD -> systemd unit. */
#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>
#include <systemd/sd-bus.h>
#include <wayland-client.h>

static void unref_message(sd_bus_message **message)
{
    sd_bus_message_unref(*message);
}

static void unref_bus(sd_bus **bus)
{
    sd_bus_unref(*bus);
}

#define CHECK(expr) do { \
    int result = (expr); \
    if (result < 0) { \
        fprintf(stderr, "%s: %s\n", #expr, strerror(-result)); \
        return 1; \
    } \
} while (0)

static int pid_from_fd(int fd, uint32_t *pid)
{
    char path[64];
    snprintf(path, sizeof(path), "/proc/self/fdinfo/%d", fd);
    FILE *info = fopen(path, "r");
    if (!info) {
        perror(path);
        return -1;
    }
    int64_t value = 0;
    char line[128];
    while (fgets(line, sizeof(line), info)) {
        if (sscanf(line, "Pid: %" SCNd64, &value) == 1) {
            break;
        }
    }
    fclose(info);
    if (value <= 0 || value > UINT32_MAX) {
        fputs("Process FD does not identify a live PID\n", stderr);
        return -1;
    }
    *pid = (uint32_t)value;
    return 0;
}

static void disconnect_display(struct wl_display **display)
{
    if (*display) {
        wl_display_disconnect(*display);
    }
}

static void close_fd(int *fd)
{
    if (*fd >= 0) {
        close(*fd);
    }
}

static void unref_creds(sd_bus_creds **credentials)
{
    sd_bus_creds_unref(*credentials);
}

int main(int argc, char **argv)
{
    const bool anchor = argc == 3 && strcmp(argv[1], "--manager-anchor") == 0;
    if (argc != 2 && !anchor) {
        fprintf(stderr, "Usage: %s <bus service | --wayland-peer | --manager-anchor bus-service>\n", argv[0]);
        return 2;
    }

    const char *dbus = "org.freedesktop.DBus";
    const char *dbus_path = "/org/freedesktop/DBus";
    const char *systemd = "org.freedesktop.systemd1";
    sd_bus *bus __attribute__((cleanup(unref_bus))) = NULL;
    sd_bus *system_bus __attribute__((cleanup(unref_bus))) = NULL;
    sd_bus_message *manager_reply __attribute__((cleanup(unref_message))) = NULL;
    sd_bus_message *owner_reply __attribute__((cleanup(unref_message))) = NULL;
    sd_bus_message *credentials __attribute__((cleanup(unref_message))) = NULL;
    sd_bus_message *unit_reply __attribute__((cleanup(unref_message))) = NULL;
    CHECK(sd_bus_open_user(&bus));
    CHECK(sd_bus_call_method(bus, dbus, dbus_path, dbus, "GetNameOwner",
                             NULL, &manager_reply, "s", systemd));
    const char *manager;
    CHECK(sd_bus_message_read(manager_reply, "s", &manager));
    if (manager[0] != ':') {
        fputs("Expected a unique user manager bus name\n", stderr);
        return 1;
    }
    int peer_fd __attribute__((cleanup(close_fd))) = -1;
    struct wl_display *display __attribute__((cleanup(disconnect_display))) = NULL;
    const char *owner = "wayland-peer";
    int fd = -1;
    uint32_t pid = 0;
    if (strcmp(argv[1], "--wayland-peer") == 0) {
        display = wl_display_connect(NULL);
        if (!display) {
            perror("wl_display_connect");
            return 1;
        }
        socklen_t size = sizeof(peer_fd);
        if (getsockopt(wl_display_get_fd(display), SOL_SOCKET, SO_PEERPIDFD, &peer_fd, &size) < 0) {
            perror("SO_PEERPIDFD");
            return 1;
        }
        fd = peer_fd;
    } else {
        CHECK(sd_bus_call_method(bus, dbus, dbus_path, dbus, "GetNameOwner",
                                 NULL, &owner_reply, "s", anchor ? argv[2] : argv[1]));
        CHECK(sd_bus_message_read(owner_reply, "s", &owner));
        CHECK(sd_bus_call_method(bus, dbus, dbus_path, dbus, "GetConnectionCredentials",
                                 NULL, &credentials, "s", owner));
        CHECK(sd_bus_message_enter_container(credentials, 'a', "{sv}"));
        int found;
        while ((found = sd_bus_message_enter_container(credentials, 'e', "sv")) > 0) {
            const char *key;
            CHECK(sd_bus_message_read(credentials, "s", &key));
            if (strcmp(key, "ProcessFD") == 0) {
                CHECK(sd_bus_message_read(credentials, "v", "h", &fd));
            } else if (strcmp(key, "ProcessID") == 0) {
                CHECK(sd_bus_message_read(credentials, "v", "u", &pid));
            } else {
                CHECK(sd_bus_message_skip(credentials, "v"));
            }
            CHECK(sd_bus_message_exit_container(credentials));
        }
        CHECK(found);
        if (fd < 0 || pid == 0) {
            fputs("Missing authenticated process credentials\n", stderr);
            return 1;
        }
    }
    uint32_t live_pid;
    if (pid_from_fd(fd, &live_pid) < 0 || (pid && pid != live_pid)) {
        fputs("Process FD and bus PID disagree\n", stderr);
        return 1;
    }
    pid = live_pid;
    sd_bus *authority = bus;
    sd_bus_message *system_manager_reply __attribute__((cleanup(unref_message))) = NULL;
    if (anchor) {
        /* Use the root-owned system bus socket, not an address from the user environment. */
        CHECK(sd_bus_new(&system_bus));
        CHECK(sd_bus_set_address(system_bus, "unix:path=/run/dbus/system_bus_socket"));
        CHECK(sd_bus_set_bus_client(system_bus, 1));
        CHECK(sd_bus_negotiate_fds(system_bus, 1));
        CHECK(sd_bus_start(system_bus));
        authority = system_bus;
        CHECK(sd_bus_call_method(authority, dbus, dbus_path, dbus, "GetNameOwner",
                                 NULL, &system_manager_reply, "s", systemd));
        CHECK(sd_bus_message_read(system_manager_reply, "s", &manager));
        if (manager[0] != ':') {
            return 1;
        }
        sd_bus_creds *root __attribute__((cleanup(unref_creds))) = NULL;
        CHECK(sd_bus_get_name_creds(authority, manager, SD_BUS_CREDS_PID | SD_BUS_CREDS_EUID, &root));
        uid_t uid;
        pid_t root_pid;
        CHECK(sd_bus_creds_get_euid(root, &uid));
        CHECK(sd_bus_creds_get_pid(root, &root_pid));
        if (uid != 0 || root_pid != 1) {
            fputs("System manager is not root PID 1\n", stderr);
            return 1;
        }
    }
    /* The borrowed bus FD or the Wayland peer FD stays open through lookup. */
    CHECK(sd_bus_call_method(authority, manager, "/org/freedesktop/systemd1",
                             "org.freedesktop.systemd1.Manager", "GetUnitByPIDFD",
                             NULL, &unit_reply, "h", fd));
    const char *sender = sd_bus_message_get_sender(unit_reply);
    if (!sender || strcmp(sender, manager) != 0) {
        fputs("PIDFD reply did not come from the selected manager\n", stderr);
        return 1;
    }
    const char *path;
    const char *unit;
    CHECK(sd_bus_message_read(unit_reply, "os", &path, &unit));
    const void *invocation;
    size_t length;
    CHECK(sd_bus_message_read_array(unit_reply, 'y', &invocation, &length));
    if (length != 16) {
        fputs("Unexpected invocation ID size\n", stderr);
        return 1;
    }
    sd_bus_message *main_reply __attribute__((cleanup(unref_message))) = NULL;
    CHECK(sd_bus_call_method(authority, manager, path, "org.freedesktop.DBus.Properties",
                             "Get", NULL, &main_reply, "ss", "org.freedesktop.systemd1.Service", "MainPID"));
    sender = sd_bus_message_get_sender(main_reply);
    if (!sender || strcmp(sender, manager) != 0) {
        return 1;
    }
    uint32_t main_pid;
    CHECK(sd_bus_message_read(main_reply, "v", "u", &main_pid));
    if (anchor) {
        sd_bus_message *state_reply __attribute__((cleanup(unref_message))) = NULL;
        CHECK(sd_bus_call_method(authority, manager, path, "org.freedesktop.DBus.Properties",
                                 "Get", NULL, &state_reply, "ss", "org.freedesktop.systemd1.Unit", "ActiveState"));
        sender = sd_bus_message_get_sender(state_reply);
        if (!sender || strcmp(sender, manager) != 0) {
            return 1;
        }
        const char *state;
        CHECK(sd_bus_message_read(state_reply, "v", "s", &state));
        char expected[64];
        snprintf(expected, sizeof(expected), "user@%ju.service", (uintmax_t)getuid());
        if (strcmp(unit, expected) != 0 || strcmp(state, "active") != 0 || main_pid != pid
            || pid_from_fd(fd, &live_pid) < 0 || live_pid != pid) {
            fputs("Peer is not the live user manager MainPID\n", stderr);
            return 3;
        }
    }
    printf("%s %u %s %u ", owner, pid, unit, main_pid);
    for (size_t i = 0; i < length; ++i) {
        printf("%02x", ((const unsigned char *)invocation)[i]);
    }
    putchar('\n');
}
