// Run under dbus-run-session. No Plasma services or wallpaper pixels involved.
#include <QCoreApplication>
#include <QDBusConnection>
#include <QDBusContext>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusUnixFileDescriptor>
#include <QTimer>

#include <cstdio>
#include <fcntl.h>
#include <sys/socket.h>
#include <unistd.h>

class Recipient : public QObject, protected QDBusContext
{
    Q_OBJECT
    Q_CLASSINFO("D-Bus Interface", "org.example.GrantProbe")
public:
    QString expectedSender;
    QByteArray expectedRequest;
    int delivered = 0;

public Q_SLOTS:
    bool deliver(const QByteArray &request, const QDBusUnixFileDescriptor &fd)
    {
        if (!calledFromDBus() || message().service() != expectedSender || request != expectedRequest
            || !fd.isValid() || (fcntl(fd.fileDescriptor(), F_GETFD) & FD_CLOEXEC) == 0) {
            return false;
        }
        char byte = 0;
        if (recv(fd.fileDescriptor(), &byte, 1, MSG_DONTWAIT) != 1 || byte != 'G') {
            return false;
        }
        ++delivered;
        expectedRequest.clear();
        return true;
    }
};

int main(int argc, char **argv)
{
    QCoreApplication app(argc, argv);
    auto shell = QDBusConnection::sessionBus();
    const auto kwin = QDBusConnection::connectToBus(QDBusConnection::SessionBus, QStringLiteral("grant-probe-kwin"));
    const auto other = QDBusConnection::connectToBus(QDBusConnection::SessionBus, QStringLiteral("grant-probe-other"));
    Recipient recipient;
    recipient.expectedSender = kwin.baseService();
    recipient.expectedRequest = QByteArrayLiteral("request");
    const auto path = QStringLiteral("/GrantProbe");
    if (!kwin.isConnected() || !other.isConnected() || kwin.baseService() == other.baseService()
        || !shell.registerObject(path, &recipient, QDBusConnection::ExportAllSlots)) {
        return 1;
    }

    int sockets[2];
    if (socketpair(AF_UNIX, SOCK_STREAM | SOCK_CLOEXEC, 0, sockets) < 0) {
        return 1;
    }
    const auto written = write(sockets[0], "G", 1);
    close(sockets[0]);
    QDBusUnixFileDescriptor fd;
    fd.giveFileDescriptor(sockets[1]);
    if (written != 1) {
        return 1;
    }

    // Wrong sender, wrong request, valid delivery, then replay.
    const bool expected[] = {false, false, true, false};
    int index = 0;
    const auto next = [&] {
        auto call = QDBusMessage::createMethodCall(shell.baseService(), path,
                                                   QStringLiteral("org.example.GrantProbe"), QStringLiteral("deliver"));
        call << (index == 1 ? QByteArrayLiteral("wrong") : QByteArrayLiteral("request")) << QVariant::fromValue(fd);
        const auto &sender = index == 0 ? other : kwin;
        return new QDBusPendingCallWatcher(sender.asyncCall(call, 1000), &app);
    };
    const auto run = [&](auto &&repeat) -> void {
        auto *watcher = next();
        QObject::connect(watcher, &QDBusPendingCallWatcher::finished, &app, [&, watcher] {
            const auto reply = watcher->reply();
            watcher->deleteLater();
            if (reply.type() != QDBusMessage::ReplyMessage || reply.signature() != QStringLiteral("b")
                || reply.arguments().constFirst().toBool() != expected[index]) {
                app.exit(1);
            } else if (++index != 4) {
                repeat(repeat);
            } else {
                app.exit(recipient.delivered == 1 ? 0 : 1);
            }
        });
    };
    QTimer::singleShot(0, &app, [&] { run(run); });
    QTimer::singleShot(6000, &app, [&] { app.exit(1); });
    const int result = app.exec();
    if (result == 0) {
        std::puts("Valid callback FD received; wrong sender, request, and replay rejected");
    }
    return result;
}

#include "probe-grant-callback.moc"
