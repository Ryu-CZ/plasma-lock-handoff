// SPDX-License-Identifier: GPL-2.0-or-later
#include "managed-identity-monitor.h"

#include <QCoreApplication>
#include <QTimer>

#include <cstdio>
#include <string_view>

int main(int argc, char **argv)
{
    if (argc != 2) {
        return 2;
    }
    const std::string_view mode(argv[1]);
    if (mode != "--resolve" && mode != "--expect-denied" && mode != "--watch-restart") {
        return 2;
    }

    QCoreApplication app(argc, argv);
    ManagedIdentity::Monitor monitor;
    uint32_t initialPid = 0;
    bool retired = false;
    QObject::connect(&monitor, &ManagedIdentity::Monitor::identityChanged, &app, [&] {
        if (const auto *snapshot = monitor.snapshot()) {
            const auto pid = snapshot->shell.process.pid;
            std::printf("Shell identity: %u\n", pid);
            std::fflush(stdout);
            if (mode != "--watch-restart") {
                app.exit(mode == "--resolve" ? 0 : 1);
            } else if (!initialPid) {
                initialPid = pid;
            } else if (retired && pid != initialPid) {
                app.exit(0);
            }
        } else if (initialPid) {
            retired = true;
            std::puts("Shell identity retired");
            std::fflush(stdout);
        }
    });
    QTimer::singleShot(0, &monitor, &ManagedIdentity::Monitor::start);
    QTimer::singleShot(mode == "--watch-restart" ? 45000 : 4500, &app, [&] {
        app.exit(mode == "--expect-denied" && !monitor.snapshot() ? 0 : 1);
    });
    return app.exec();
}
