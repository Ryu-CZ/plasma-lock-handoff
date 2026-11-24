// Run against a disposable KWin wrapper session.
#include <QGuiApplication>
#include <qguiapplication_platform.h>
#include <wayland-client.h>

#include <cstdio>
#include <fstream>
#include <string>
#include <string_view>
#include <sys/socket.h>
#include <unistd.h>

int main(int argc, char **argv)
{
    if (argc != 2) {
        std::fputs("Usage: probe-wayland-peer <expected wrapper PID>\n", stderr);
        return 2;
    }
    QGuiApplication app(argc, argv);
    const auto *wayland = app.nativeInterface<QNativeInterface::QWaylandApplication>();
    if (!wayland || !wayland->display()) {
        std::fputs("Qt is not using Wayland\n", stderr);
        return 1;
    }

    int pidfd = -1;
    socklen_t size = sizeof(pidfd);
    if (getsockopt(wl_display_get_fd(wayland->display()), SOL_SOCKET, SO_PEERPIDFD, &pidfd, &size) < 0) {
        std::perror("SO_PEERPIDFD");
        return 1;
    }

    std::ifstream info("/proc/self/fdinfo/" + std::to_string(pidfd));
    for (std::string line; std::getline(info, line);) {
        if (line.starts_with("Pid:\t")) {
            const auto pid = std::string_view(line).substr(5);
            std::printf("Qt Wayland socket peer PID: %.*s (expected wrapper: %s)\n", int(pid.size()), pid.data(), argv[1]);
            // Keep the pidfd open until the comparison is done.
            const bool matches = pid == argv[1] && pid != "-1";
            close(pidfd);
            return matches ? 0 : 3;
        }
    }
    close(pidfd);
    std::fputs("Could not read live PID from peer pidfd\n", stderr);
    return 1;
}
