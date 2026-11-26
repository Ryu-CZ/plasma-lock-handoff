// SPDX-License-Identifier: GPL-2.0-or-later
#include "managed-identity-monitor.h"

#include <QDBusArgument>
#include <QDBusPendingCallWatcher>
#include <QDBusServiceWatcher>
#include <QLoggingCategory>
#include <QSocketNotifier>
#include <QtConcurrentRun>

#include <unistd.h>

namespace ManagedIdentity
{
namespace
{
Q_LOGGING_CATEGORY(lcIdentity, "org.kde.lockwallpaper.identity", QtInfoMsg)

constexpr auto systemBus = "unix:path=/run/dbus/system_bus_socket";
constexpr auto manager = "org.freedesktop.systemd1";
constexpr auto userConnection = "wallpaper-identity-user";
constexpr auto systemConnection = "wallpaper-identity-system";
using namespace Qt::StringLiterals;

QString busId(const QDBusConnection &bus)
{
    const auto driver = u"org.freedesktop.DBus"_s;
    const auto call = QDBusMessage::createMethodCall(driver, u"/org/freedesktop/DBus"_s, driver, u"GetId"_s);
    const auto reply = bus.call(call, QDBus::Block, 150);
    if (reply.type() != QDBusMessage::ReplyMessage || reply.signature() != u"s"_s) {
        return {};
    }
    return reply.arguments().constFirst().toString();
}
}

Monitor::Monitor(QObject *parent)
    : QObject(parent)
    , m_address(QString::fromLocal8Bit(qgetenv("DBUS_SESSION_BUS_ADDRESS")))
    , m_user(QString::fromLatin1(userConnection))
    , m_system(QString::fromLatin1(systemConnection))
{
    m_retry.setInterval(1000);
    m_expiry.setInterval(3000);
    m_expiry.setTimerType(Qt::PreciseTimer);
    m_expiry.setSingleShot(true);
    connect(&m_retry, &QTimer::timeout, this, &Monitor::request);
    connect(&m_expiry, &QTimer::timeout, this, &Monitor::invalidate);
}

Monitor::~Monitor()
{
    m_pids.clear();
    QDBusConnection::disconnectFromBus(QString::fromLatin1(userConnection));
    QDBusConnection::disconnectFromBus(QString::fromLatin1(systemConnection));
}

const Snapshot *Monitor::snapshot() const
{
    return m_active ? &*m_active : nullptr;
}

void Monitor::start()
{
    if (m_started || m_address != u"unix:path=/run/user/%1/bus"_s.arg(getuid())) {
        return;
    }
    m_started = true;
    m_user = QDBusConnection::connectToBus(m_address, QString::fromLatin1(userConnection));
    m_system = QDBusConnection::connectToBus(QString::fromLatin1(systemBus), QString::fromLatin1(systemConnection));
    for (auto *bus : {&m_user, &m_system}) {
        auto names = QStringList{QString::fromLatin1(manager)};
        if (bus == &m_user) {
            names += {u"org.kde.KWin"_s, u"org.kde.KWinWrapper"_s, u"org.kde.plasmashell"_s};
        }
        auto *watch = new QDBusServiceWatcher(this);
        watch->setConnection(*bus);
        watch->setWatchMode(QDBusServiceWatcher::WatchForOwnerChange);
        watch->setWatchedServices(names);
        connect(watch, &QDBusServiceWatcher::serviceOwnerChanged, this, &Monitor::invalidate);
    }
    connect(&m_worker, &QFutureWatcherBase::finished, this, [this] {
        const auto result = m_worker.result();
        m_pending = false;
        if (m_epoch != m_requestEpoch) {
            return;
        }
        if (!result || std::chrono::steady_clock::now() - m_requestedAt > std::chrono::milliseconds(1700)
            || !m_user.isConnected() || !m_system.isConnected()) {
            invalidate();
            return;
        }
        accept(*result);
    });
    m_retry.start();
    request();
}

void Monitor::request()
{
    if (m_pending) {
        return;
    }
    if (!m_user.isConnected() || !m_system.isConnected()) {
        invalidate();
        return; // Fail closed until the desktop starts again after bus loss.
    }
    m_pending = true;
    m_requestEpoch = m_epoch;
    m_requestedAt = std::chrono::steady_clock::now();
    m_worker.setFuture(QtConcurrent::run([address = m_address.toStdString(), user = m_user, system = m_system, session = QDBusConnection::sessionBus()]() -> std::optional<Snapshot> {
        auto snapshot = resolve(address);
        if (!snapshot || snapshot->userBusId.empty() || snapshot->systemBusId.empty()) {
            return std::nullopt;
        }
        // A unique name or subscription only means something on one bus instance.
        if (busId(user).toStdString() != snapshot->userBusId
            || busId(session).toStdString() != snapshot->userBusId
            || busId(system).toStdString() != snapshot->systemBusId) {
            return std::nullopt;
        }
        return snapshot;
    }));
}

void Monitor::clear()
{
    m_pids.clear();
    m_expiry.stop();
    if (m_active) {
        qCInfo(lcIdentity) << "Lock wallpaper identity revoked";
        m_active.reset();
        Q_EMIT identityChanged();
    }
}

void Monitor::invalidate()
{
    ++m_epoch;
    clear();
}

void Monitor::unitChanged(const QDBusMessage &message)
{
    // Properties on unrelated units must not cause revoke/regrant churn.
    const auto path = message.path();
    const auto prefix = u"/org/freedesktop/systemd1/unit/"_s;
    if (!path.startsWith(prefix)) {
        return;
    }
    const auto unit = QStringView(path).sliced(prefix.size());
    if (unit != u"plasma_2dplasmashell_2eservice" && unit != u"plasma_2dkwin_5fwayland_2eservice"
        && unit != u"user_40%1_2eservice"_s.arg(getuid())) {
        return;
    }
    const auto args = message.arguments();
    if (message.signature() != u"sa{sv}as"_s) {
        invalidate();
        return;
    }
    const auto changed = qdbus_cast<QVariantMap>(args.at(1));
    const auto removed = args.at(2).toStringList();
    const Service *service = nullptr;
    if (m_active) {
        if (unit == u"plasma_2dplasmashell_2eservice") {
            service = &m_active->shell;
        } else if (unit == u"plasma_2dkwin_5fwayland_2eservice") {
            service = &m_active->wrapper;
        } else {
            service = &m_active->userManager;
        }
    }
    // systemd can repeat values after unrelated jobs. Only exact matches
    // against an active snapshot may be ignored; pending lookups stay guarded.
    const QVariantMap expected = service
        ? QVariantMap{{u"ActiveState"_s, u"active"_s},
                      {u"MainPID"_s, service->mainPid},
                      {u"InvocationID"_s, QByteArray(reinterpret_cast<const char *>(service->invocation.data()), service->invocation.size())}}
        : QVariantMap{};
    for (const auto &key : {u"ActiveState"_s, u"InvocationID"_s, u"MainPID"_s}) {
        if (removed.contains(key)
            || (changed.contains(key) && (!expected.contains(key)
                || changed.value(key).metaType() != expected.value(key).metaType()
                || changed.value(key) != expected.value(key)))) {
            invalidate();
            return;
        }
    }
}

void Monitor::subscribe(QDBusConnection &bus, Subscription &subscription, const std::string &owner)
{
    const auto name = QString::fromStdString(owner);
    if (subscription.confirmed == name || (subscription.pending && subscription.hooked == name)) {
        return;
    }
    subscription.confirmed.clear();
    if (!subscription.hooked.isEmpty() && subscription.hooked != name) {
        bus.disconnect(subscription.hooked, QString(), u"org.freedesktop.DBus.Properties"_s, u"PropertiesChanged"_s,
                       this, SLOT(unitChanged(QDBusMessage)));
        subscription.hooked.clear();
    }
    // Keep the hook across failed or superseded Subscribe calls: QtDBus
    // rejects connecting the same hook again, which would block every retry.
    if (subscription.hooked.isEmpty()) {
        if (!bus.connect(name, QString(), u"org.freedesktop.DBus.Properties"_s, u"PropertiesChanged"_s,
                         this, SLOT(unitChanged(QDBusMessage)))) {
            qCWarning(lcIdentity) << "Cannot watch systemd unit changes from" << name;
            return;
        }
        subscription.hooked = name;
    }
    auto call = QDBusMessage::createMethodCall(name, u"/org/freedesktop/systemd1"_s,
                                                u"org.freedesktop.systemd1.Manager"_s, u"Subscribe"_s);
    subscription.pending = true;
    auto *watch = new QDBusPendingCallWatcher(bus.asyncCall(call, 1000), this);
    connect(watch, &QDBusPendingCallWatcher::finished, this, [this, watch, &subscription, name, serial = ++subscription.serial] {
        const auto reply = watch->reply();
        watch->deleteLater();
        if (serial != subscription.serial || subscription.hooked != name) {
            return; // Superseded by a later call or an owner change.
        }
        subscription.pending = false;
        if (reply.type() != QDBusMessage::ReplyMessage
            && reply.errorName() != u"org.freedesktop.systemd1.AlreadySubscribed"_s) {
            qCWarning(lcIdentity) << "systemd Subscribe failed on" << name << reply.errorName();
            return; // The next accepted snapshot sends Subscribe again.
        }
        subscription.confirmed = name;
        // A lookup already running may predate the subscription and miss a
        // unit change. Discard it; the next retry can authorize.
        invalidate();
    });
}

void Monitor::accept(Snapshot snapshot)
{
    if (m_active && m_active->systemBusId == snapshot.systemBusId && m_active->userBusId == snapshot.userBusId
        && m_active->systemManager.sameIdentity(snapshot.systemManager)
        && m_active->userManager.sameIdentity(snapshot.userManager) && m_active->shell.sameIdentity(snapshot.shell)
        && m_active->compositor.sameIdentity(snapshot.compositor) && m_active->wrapper.sameIdentity(snapshot.wrapper)) {
        m_expiry.start();
        return;
    }
    invalidate();
    if (m_subscribedUser.confirmed != QString::fromStdString(snapshot.userManager.owner)
        || m_subscribedSystem.confirmed != QString::fromStdString(snapshot.systemManager.owner)) {
        subscribe(m_user, m_subscribedUser, snapshot.userManager.owner);
        subscribe(m_system, m_subscribedSystem, snapshot.systemManager.owner);
        // Never authorize from the snapshot used to start the subscription.
        return;
    }
    for (const auto *service : {&snapshot.systemManager, &snapshot.userManager, &snapshot.shell, &snapshot.compositor, &snapshot.wrapper}) {
        if (!service->process.live()) {
            m_pids.clear();
            return;
        }
        auto notifier = std::make_unique<QSocketNotifier>(*service->process.pidfd, QSocketNotifier::Read);
        connect(notifier.get(), &QSocketNotifier::activated, this, [this] { invalidate(); });
        m_pids.push_back(std::move(notifier));
    }
    m_active = std::move(snapshot);
    m_expiry.start();
    qCInfo(lcIdentity) << "Lock wallpaper identity granted to shell" << m_active->shell.process.pid;
    Q_EMIT identityChanged();
}
}
