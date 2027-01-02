// SPDX-License-Identifier: MPL-2.0
#include "settings.h"

#include "compositor.h"

#include <KConfigGroup>
#include <KJsonUtils>

#include <QCoreApplication>
#include <QDBusConnection>
#include <QDir>
#include <QFile>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>
#include <QUrl>

using namespace Qt::StringLiterals;

PanelSettings::PanelSettings(QObject *parent)
    : QObject(parent)
    , m_config(KSharedConfig::openConfig(u"kinolunedesktoprc"_s))
    , m_watcher(KConfigWatcher::create(m_config))
{
    findViews();
    connect(m_watcher.get(), &KConfigWatcher::configChanged, this, &PanelSettings::changed);
    connect(Compositor::self(), &Compositor::changed, this, &PanelSettings::changed);
    // The name belongs to the panel; a page of settings that shows the views only reads and writes.
    if (QCoreApplication::applicationName() == "plasmashell"_L1) {
        QDBusConnection bus = QDBusConnection::sessionBus();
        bus.registerObject(u"/Panel"_s, this, QDBusConnection::ExportScriptableSlots | QDBusConnection::ExportScriptableSignals);
        bus.registerService(u"org.kinolune.Panel"_s);
    }
}

QString PanelSettings::view() const
{
    const QString id = m_config->group(u"Panel"_s).readEntry("view", u"panel"_s);
    // A view that is no longer installed must not leave a person without a panel.
    return listViews().contains(id) ? id : u"panel"_s;
}

QString PanelSettings::glass() const
{
    return m_config->group(u"Panel"_s).readEntry("glass", u"auto"_s);
}

bool PanelSettings::blur() const
{
    return Compositor::self()->hasBlur();
}

int PanelSettings::best() const
{
    return Compositor::self()->hasGlass() ? 2 : blur() ? 1 : 0;
}

int PanelSettings::matter() const
{
    const QString wanted = glass();
    return wanted == "solid"_L1 ? 0 : wanted == "matte"_L1 ? (blur() ? 1 : 0) : best();
}

qreal PanelSettings::pace() const
{
    bool right = false;
    const qreal pace = qEnvironmentVariable("KINOLUNE_PANEL_PACE").toDouble(&right);
    return right && pace > 0 ? pace : 1;
}

QStringList PanelSettings::listViews() const
{
    QStringList ids;
    for (const QVariant &view : m_views) {
        ids << view.toMap().value(u"id"_s).toString();
    }
    return ids;
}

bool PanelSettings::setView(const QString &id)
{
    if (!listViews().contains(id)) {
        return false;
    }
    write(u"view"_s, id);
    return true;
}

bool PanelSettings::setGlass(const QString &glass)
{
    if (!QStringList{u"auto"_s, u"clear"_s, u"matte"_s, u"solid"_s}.contains(glass)) {
        return false;
    }
    write(u"glass"_s, glass);
    return true;
}

void PanelSettings::write(const QString &key, const QString &value)
{
    KConfigGroup group = m_config->group(u"Panel"_s);
    if (group.readEntry(key) != value) {
        group.writeEntry(key, value, KConfig::Notify);
        group.syncNow();
        Q_EMIT changed();
    }
}

void PanelSettings::findViews()
{
    QVariantList views;
    QStringList seen;
    // The home of the person comes first, so a view can be tried without touching the system.
    for (const QString &base : QStandardPaths::locateAll(QStandardPaths::GenericDataLocation, u"kinolune-os/panel-views"_s, QStandardPaths::LocateDirectory)) {
        for (const QString &id : QDir(base).entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name)) {
            const QString folder = base + u'/' + id;
            QFile file(folder + "/metadata.json"_L1);
            if (seen.contains(id) || !QFile::exists(folder + "/View.qml"_L1) || !file.open(QIODevice::ReadOnly)) {
                continue;
            }
            const QJsonObject data = QJsonDocument::fromJson(file.readAll()).object();
            seen << id;
            const QVariantMap view{{u"id"_s, id},
                                   {u"name"_s, KJsonUtils::readTranslatedString(data, u"Name"_s, id)},
                                   {u"comment"_s, KJsonUtils::readTranslatedString(data, u"Comment"_s)},
                                   {u"order"_s, data.value("Order"_L1).toInt(100)},
                                   {u"source"_s, QUrl::fromLocalFile(folder + "/View.qml"_L1)}};
            auto at = std::find_if(views.begin(), views.end(), [&](const QVariant &other) {
                return other.toMap().value(u"order"_s).toInt() > view.value(u"order"_s).toInt();
            });
            views.insert(at, view);
        }
    }
    if (views != m_views) {
        m_views = views;
        Q_EMIT viewsChanged();
        Q_EMIT changed();
    }
}
