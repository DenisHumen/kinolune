// SPDX-License-Identifier: MPL-2.0
#include "badges.h"

#include <QDBusConnection>
#include <QDBusMessage>

#include <algorithm>
#include <cmath>

using namespace Qt::StringLiterals;

Badges::Badges(QObject *parent)
    : QObject(parent)
{
    QDBusConnection bus = QDBusConnection::sessionBus();
    m_watcher.setConnection(bus);
    m_watcher.setWatchMode(QDBusServiceWatcher::WatchForUnregistration);
    connect(&m_watcher, &QDBusServiceWatcher::serviceUnregistered, this, &Badges::forget);
    bus.connect({}, {}, u"com.canonical.Unity.LauncherEntry"_s, u"Update"_s, this, SLOT(update(QString, QVariantMap)));
    // Some programs speak only where somebody has this name. In a stock panel it is already taken.
    bus.registerService(u"com.canonical.Unity"_s);
}

void Badges::update(const QString &uri, const QVariantMap &properties)
{
    const QString sender = message().service();
    if (!m_said.contains(sender)) {
        m_watcher.addWatchedService(sender);
    }
    take(sender, uri, properties);
}

void Badges::take(const QString &sender, const QString &uri, const QVariantMap &properties)
{
    QString id = uri;
    id.remove(u"application://"_s);
    if (id.endsWith(".desktop"_L1)) {
        id.chop(8);
    }
    if (id.isEmpty()) {
        return;
    }
    // Only what changed is sent.
    m_said[sender][id].insert(properties);
    sum();
}

void Badges::forget(const QString &sender)
{
    m_watcher.removeWatchedService(sender);
    if (m_said.remove(sender)) {
        sum();
    }
}

void Badges::sum()
{
    QVariantMap all;
    for (const auto &programs : std::as_const(m_said)) {
        for (auto it = programs.cbegin(); it != programs.cend(); ++it) {
            const QVariantMap &said = it.value();
            const qlonglong count = said.value(u"count-visible"_s).toBool() ? std::clamp<qlonglong>(said.value(u"count"_s).toLongLong(), 0, 1'000'000) : 0;
            double progress = said.value(u"progress-visible"_s).toBool() ? said.value(u"progress"_s).toDouble() : -1;
            // A hundredth is enough for a line of 34 px: no redraw for less.
            progress = !std::isfinite(progress) ? 0 : progress < 0 ? -1 : std::round(std::min(progress, 1.0) * 100) / 100;
            const bool urgent = said.value(u"urgent"_s).toBool();
            if (count == 0 && progress < 0 && !urgent) {
                continue;
            }
            const QVariantMap other = all.value(it.key()).toMap();
            all[it.key()] = QVariantMap{{u"count"_s, int(std::max<qlonglong>(count, other.value(u"count"_s).toLongLong()))},
                                        {u"progress"_s, std::max(progress, other.value(u"progress"_s, -1.0).toDouble())},
                                        {u"urgent"_s, urgent || other.value(u"urgent"_s).toBool()}};
        }
    }
    if (all != m_programs) {
        m_programs = all;
        Q_EMIT changed();
    }
}
