// SPDX-License-Identifier: MPL-2.0
//
// What programs tell about themselves on the session bus: unread messages and the progress of a
// download. The signal com.canonical.Unity.LauncherEntry.Update is what programs use; Plasma
// sends the copying of files the same way.
#pragma once

#include <QDBusContext>
#include <QDBusServiceWatcher>
#include <QHash>
#include <QObject>
#include <QVariantMap>
#include <QtQml/qqmlregistration.h>

class Badges : public QObject, protected QDBusContext
{
    Q_OBJECT
    QML_ELEMENT
    // By the name of the desktop file without its ending: {count, progress (0 to 1, or -1), urgent}.
    // Only programs that have something to say are here.
    Q_PROPERTY(QVariantMap programs READ programs NOTIFY changed)

public:
    explicit Badges(QObject *parent = nullptr);

    QVariantMap programs() const { return m_programs; }
    void take(const QString &sender, const QString &uri, const QVariantMap &properties);
    void forget(const QString &sender);

Q_SIGNALS:
    void changed();

private Q_SLOTS:
    void update(const QString &uri, const QVariantMap &properties);

private:
    void sum();

    // The same program can be named by several senders: itself, and Plasma for its files.
    QHash<QString, QHash<QString, QVariantMap>> m_said; // sender, program
    QVariantMap m_programs;
    QDBusServiceWatcher m_watcher;
};
