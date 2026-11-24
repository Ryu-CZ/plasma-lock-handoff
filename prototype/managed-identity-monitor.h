// SPDX-License-Identifier: GPL-2.0-or-later
#pragma once

#include "managed-identity.h"

#include <QDBusConnection>
#include <QDBusMessage>
#include <QFutureWatcher>
#include <QObject>
#include <QTimer>

#include <chrono>
#include <memory>
#include <vector>

class QDBusServiceWatcher;
class QSocketNotifier;

namespace ManagedIdentity
{
// One monitor per consumer. Construct after its Qt session connection exists.
class Monitor final : public QObject
{
    Q_OBJECT
public:
    explicit Monitor(QObject *parent = nullptr);
    ~Monitor() override;

    const Snapshot *snapshot() const;
    void start();

Q_SIGNALS:
    void identityChanged();

private Q_SLOTS:
    void unitChanged(const QDBusMessage &message);

private:
    void request();
    void invalidate();
    void accept(Snapshot snapshot);
    void subscribe(QDBusConnection &bus, QString &subscribedOwner, const std::string &owner);
    void clear();

    QString m_address;
    QDBusConnection m_user;
    QDBusConnection m_system;
    QTimer m_retry;
    QTimer m_expiry;
    QFutureWatcher<std::optional<Snapshot>> m_worker;
    std::optional<Snapshot> m_active;
    std::vector<std::unique_ptr<QSocketNotifier>> m_pids;
    QString m_subscribedUser;
    QString m_subscribedSystem;
    std::chrono::steady_clock::time_point m_requestedAt;
    uint64_t m_epoch = 0;
    uint64_t m_requestEpoch = 0;
    bool m_pending = false;
    bool m_started = false;
};
}
