/* Disposable libwayland probe. No Qt, compositor, or host socket. */
#define _GNU_SOURCE
#include <assert.h>
#include <poll.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>
#include <wayland-client.h>
#include <wayland-server.h>

static const struct wl_interface probe_interface = {
    .name = "probe_private_global_v1",
    .version = 1,
};

struct client {
    pid_t pid;
    int control;
    struct wl_client *server;
    int pidfd;
};

static struct client clients[2];
static struct wl_client *selected;

static bool visible(const struct wl_client *client, const struct wl_global *global, void *data)
{
    (void)data;
    return wl_global_get_interface(global) == &probe_interface && client == selected;
}

static void bind_probe(struct wl_client *client, void *data, uint32_t version, uint32_t id)
{
    (void)client;
    (void)data;
    (void)version;
    (void)id;
    abort(); /* This probe verifies registry visibility, not binding. */
}

struct counts {
    int added;
    int removed;
    uint32_t name;
};

static void global(void *data, struct wl_registry *registry, uint32_t name, const char *interface, uint32_t version)
{
    (void)registry;
    (void)version;
    struct counts *counts = data;
    if (strcmp(interface, probe_interface.name) == 0) {
        ++counts->added;
        counts->name = name;
    }
}

static void removed(void *data, struct wl_registry *registry, uint32_t name)
{
    (void)registry;
    struct counts *counts = data;
    if (name == counts->name) {
        ++counts->removed;
    }
}

static void run_client(int control, const char *socket_name)
{
    assert(unsetenv("WAYLAND_SOCKET") == 0);
    struct wl_display *display = wl_display_connect(socket_name);
    assert(display);
    struct wl_registry *registry = wl_display_get_registry(display);
    struct counts counts = {0};
    static const struct wl_registry_listener listener = {global, removed};
    assert(wl_registry_add_listener(registry, &listener, &counts) == 0);
    char command;
    while (recv(control, &command, 1, 0) == 1) {
        assert(wl_display_roundtrip(display) >= 0);
        assert(send(control, &counts, sizeof(counts), MSG_NOSIGNAL) == sizeof(counts));
    }
    wl_registry_destroy(registry);
    wl_display_disconnect(display);
    _exit(0);
}

static void connected(struct wl_listener *listener, void *data)
{
    (void)listener;
    struct wl_client *client = data;
    int pidfd = -1;
    socklen_t size = sizeof(pidfd);
    assert(getsockopt(wl_client_get_fd(client), SOL_SOCKET, SO_PEERPIDFD, &pidfd, &size) == 0);
    char path[64];
    snprintf(path, sizeof(path), "/proc/self/fdinfo/%d", pidfd);
    FILE *info = fopen(path, "r");
    assert(info);
    char line[128];
    int pid = -1;
    while (fgets(line, sizeof(line), info) && sscanf(line, "Pid: %d", &pid) != 1) {
    }
    fclose(info);
    for (size_t i = 0; i < 2; ++i) {
        if (clients[i].pid == pid) {
            assert(!clients[i].server);
            clients[i].server = client;
            clients[i].pidfd = pidfd;
            return;
        }
    }
    abort();
}

static void expect(struct wl_display *display, struct client *client, int added, int removed_count)
{
    assert(send(client->control, "S", 1, MSG_NOSIGNAL) == 1);
    struct pollfd control = {.fd = client->control, .events = POLLIN};
    struct counts counts;
    for (int attempt = 0; attempt < 200; ++attempt) {
        assert(wl_event_loop_dispatch(wl_display_get_event_loop(display), 10) >= 0);
        wl_display_flush_clients(display);
        if (poll(&control, 1, 0) > 0) {
            assert(recv(client->control, &counts, sizeof(counts), 0) == sizeof(counts));
            assert(counts.added == added && counts.removed == removed_count);
            return;
        }
    }
    abort();
}

int main(void)
{
    /* Require a private test runtime directory supplied by the runner. */
    assert(getenv("XDG_RUNTIME_DIR") && getenv("XDG_RUNTIME_DIR")[0] == '/');
    struct wl_display *display = wl_display_create();
    assert(display);
    const char *socket_name = wl_display_add_socket_auto(display);
    assert(socket_name);
    wl_display_set_global_filter(display, visible, NULL);
    struct wl_listener listener = {.notify = connected};
    wl_display_add_client_created_listener(display, &listener);
    for (size_t i = 0; i < 2; ++i) {
        int sockets[2];
        assert(socketpair(AF_UNIX, SOCK_SEQPACKET | SOCK_CLOEXEC, 0, sockets) == 0);
        clients[i].pid = fork();
        assert(clients[i].pid >= 0);
        close(sockets[clients[i].pid ? 1 : 0]);
        if (clients[i].pid == 0) {
            if (i == 1) {
                close(clients[0].control);
            }
            run_client(sockets[1], socket_name);
        }
        clients[i].control = sockets[0];
    }

    expect(display, &clients[0], 0, 0);
    expect(display, &clients[1], 0, 0);
    assert(clients[0].server && clients[1].server && clients[0].server != clients[1].server);
    selected = clients[0].server;
    struct wl_global *first = wl_global_create(display, &probe_interface, 1, NULL, bind_probe);
    assert(first);
    expect(display, &clients[0], 1, 0);
    expect(display, &clients[1], 0, 0);

    selected = NULL;
    wl_global_destroy(first);
    expect(display, &clients[0], 1, 1);
    expect(display, &clients[1], 0, 0);
    selected = clients[1].server;
    struct wl_global *second = wl_global_create(display, &probe_interface, 1, NULL, bind_probe);
    assert(second);
    expect(display, &clients[0], 1, 1);
    expect(display, &clients[1], 1, 0);
    wl_global_destroy(second);

    for (size_t i = 0; i < 2; ++i) {
        close(clients[i].control);
        close(clients[i].pidfd);
        int status;
        assert(waitpid(clients[i].pid, &status, 0) == clients[i].pid && status == 0);
    }
    wl_display_destroy_clients(display);
    wl_display_destroy(display);
    puts("Accepted sockets identified both client pidfds; late global visible only to selected client before and after retirement");
}
