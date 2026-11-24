/* Read-only probe: bus owner -> authenticated process FD -> systemd unit. */
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <systemd/sd-bus.h>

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

int main(int argc, char **argv)
{
    if (argc != 2) {
        fprintf(stderr, "Usage: %s <bus service>\n", argv[0]);
        return 2;
    }

    const char *dbus = "org.freedesktop.DBus";
    const char *dbus_path = "/org/freedesktop/DBus";
    const char *systemd = "org.freedesktop.systemd1";
    sd_bus *bus __attribute__((cleanup(unref_bus))) = NULL;
    sd_bus_message *owner_reply __attribute__((cleanup(unref_message))) = NULL;
    sd_bus_message *credentials __attribute__((cleanup(unref_message))) = NULL;
    sd_bus_message *unit_reply __attribute__((cleanup(unref_message))) = NULL;
    CHECK(sd_bus_open_user(&bus));
    CHECK(sd_bus_call_method(bus, dbus, dbus_path, dbus, "GetNameOwner",
                             NULL, &owner_reply, "s", argv[1]));
    const char *owner;
    CHECK(sd_bus_message_read(owner_reply, "s", &owner));
    CHECK(sd_bus_call_method(bus, dbus, dbus_path, dbus, "GetConnectionCredentials",
                             NULL, &credentials, "s", owner));
    CHECK(sd_bus_message_enter_container(credentials, 'a', "{sv}"));
    int fd = -1;
    uint32_t pid = 0;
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
    /* credentials owns the borrowed FD until after this call. */
    CHECK(sd_bus_call_method(bus, systemd, "/org/freedesktop/systemd1",
                             "org.freedesktop.systemd1.Manager", "GetUnitByPIDFD",
                             NULL, &unit_reply, "h", fd));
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
    uint32_t main_pid;
    CHECK(sd_bus_get_property_trivial(bus, systemd, path, "org.freedesktop.systemd1.Service",
                                      "MainPID", NULL, 'u', &main_pid));
    printf("%s %u %s %u ", owner, pid, unit, main_pid);
    for (size_t i = 0; i < length; ++i) {
        printf("%02x", ((const unsigned char *)invocation)[i]);
    }
    putchar('\n');
}
