// SPDX-License-Identifier: MPL-2.0
#include "lookpage.h"

#include <KConfigGroup>
#include <KJsonUtils>
#include <KPluginFactory>

#include <QDBusConnection>
#include <QDBusConnectionInterface>
#include <QDBusMessage>
#include <QDBusPendingCallWatcher>
#include <QDBusPendingReply>
#include <QDBusServiceWatcher>
#include <QDir>
#include <QFile>
#include <QGuiApplication>
#include <QJsonDocument>
#include <QJsonObject>
#include <QProcess>

using namespace Qt::StringLiterals;

K_PLUGIN_CLASS_WITH_JSON(LookPage, "kcm_kinolune_look.json")

namespace
{
const QString Dark = u"org.kinolune.onyx.desktop"_s, Light = u"org.kinolune.onyxlight.desktop"_s;
const QString Panel = u"org.kinolune.Panel"_s;
const QString Plasma = u"org.kde.plasmashell"_s, Shell = u"/PlasmaShell"_s, ShellInterface = u"org.kde.PlasmaShell"_s;
const QString Films = u"org.kinolune.livewallpaper"_s, FilmFolder = u"/usr/share/kinolune-os/live-wallpaper/"_s; // DIST-059
const QString Pictures = u"/usr/share/wallpapers/"_s;

// "10-graphite" stands before "20-dusk" and is called graphite, as the wallpaper itself does it.
QString filmName(const QString &folder)
{
    return folder.section(u'-', 0, 0).toInt() > 0 ? folder.section(u'-', 1) : folder;
}
}

LookPage::LookPage(QObject *parent, const KPluginMetaData &data)
    : KQuickConfigModule(parent, data)
    , m_config(KSharedConfig::openConfig(u"kdeglobals"_s))
    , m_watcher(KConfigWatcher::create(m_config))
{
    setButtons(NoAdditionalButton);
    connect(m_watcher.get(), &KConfigWatcher::configChanged, this, &LookPage::lookChanged);

    QDBusConnection bus = QDBusConnection::sessionBus();
    m_panel = bus.interface()->isServiceRegistered(Panel);
    auto watcher = new QDBusServiceWatcher(Panel, bus, QDBusServiceWatcher::WatchForOwnerChange, this);
    connect(watcher, &QDBusServiceWatcher::serviceOwnerChanged, this, [this](const QString &, const QString &, const QString &now) {
        m_panel = !now.isEmpty();
        Q_EMIT panelChanged();
    });

    findWallpapers();
    bus.connect(Plasma, Shell, ShellInterface, u"wallpaperChanged"_s, this, SLOT(readWallpaper()));
    readWallpaper();
}

QString LookPage::look() const
{
    const KConfigGroup group = m_config->group(u"KDE"_s);
    if (group.readEntry("AutomaticLookAndFeel", false)) {
        const bool ours = group.readEntry("DefaultDarkLookAndFeel") == Dark && group.readEntry("DefaultLightLookAndFeel") == Light;
        return ours ? u"auto"_s : QString();
    }
    const QString id = group.readEntry("LookAndFeelPackage");
    return id == Dark ? u"dark"_s : id == Light ? u"light"_s : QString();
}

void LookPage::chooseLook(const QString &look)
{
    if (look == this->look()) {
        return;
    }
    if (look == "auto"_L1) {
        // The switcher of Plasma takes it from here: it reads these three and changes the theme.
        KConfigGroup group = m_config->group(u"KDE"_s);
        group.writeEntry("DefaultDarkLookAndFeel", Dark, KConfig::Notify);
        group.writeEntry("DefaultLightLookAndFeel", Light, KConfig::Notify);
        group.writeEntry("AutomaticLookAndFeel", true, KConfig::Notify);
        group.syncNow();
        Q_EMIT lookChanged();
    } else {
        // It also ends the change by the time of the day, and leaves the panel and the wallpaper.
        QProcess::startDetached(u"plasma-apply-lookandfeel"_s, {u"--apply"_s, look == "light"_L1 ? Light : Dark});
    }
}

void LookPage::findWallpapers()
{
    if (QFile::exists(u"/usr/share/plasma/wallpapers/"_s + Films + "/metadata.json"_L1)) {
        for (const QString &folder : QDir(FilmFolder).entryList(QDir::Dirs | QDir::NoDotAndDotDot, QDir::Name)) {
            const QUrl still = QUrl::fromLocalFile(FilmFolder + folder + "/still.webp"_L1);
            if (QFile::exists(still.toLocalFile())) {
                m_wallpapers << QVariantMap{{u"id"_s, u"film:"_s + filmName(folder)}, {u"name"_s, filmName(folder)}, {u"dark"_s, still}, {u"light"_s, still}};
            }
        }
    }
    for (const QString &folder : QDir(Pictures).entryList({u"Kinolune*"_s}, QDir::Dirs, QDir::Name)) {
        QFile file(Pictures + folder + "/metadata.json"_L1);
        if (!file.open(QIODevice::ReadOnly)) {
            continue;
        }
        const auto picture = [&](const QString &part) {
            const QDir images(Pictures + folder + "/contents/"_L1 + part);
            const QStringList files = images.entryList(QDir::Files);
            return files.isEmpty() ? QUrl() : QUrl::fromLocalFile(images.filePath(files.first()));
        };
        const QUrl light = picture(u"images"_s), dark = picture(u"images_dark"_s);
        const QJsonObject about = QJsonDocument::fromJson(file.readAll()).object().value("KPlugin"_L1).toObject();
        m_wallpapers << QVariantMap{{u"id"_s, folder}, {u"name"_s, KJsonUtils::readTranslatedString(about, u"Name"_s, folder)},
                                    {u"dark"_s, dark.isEmpty() ? light : dark}, {u"light"_s, light}};
    }
}

void LookPage::readWallpaper()
{
    QDBusMessage ask = QDBusMessage::createMethodCall(Plasma, Shell, ShellInterface, u"wallpaper"_s);
    ask << uint(0);
    auto call = new QDBusPendingCallWatcher(QDBusConnection::sessionBus().asyncCall(ask), this);
    connect(call, &QDBusPendingCallWatcher::finished, this, [this, call] {
        call->deleteLater();
        const QDBusPendingReply<QVariantMap> reply = *call;
        if (reply.isError()) {
            return;
        }
        const QVariantMap now = reply.value();
        const QString plugin = now.value(u"wallpaperPlugin"_s).toString();
        QString id;
        QUrl picture;
        if (plugin == Films) {
            id = now.value(u"Film"_s).toString();
            id = id.isEmpty() ? QString() : u"film:"_s + filmName(id);
        } else if (plugin == "org.kde.image"_L1) {
            const QString image = now.value(u"Image"_s).toString();
            id = QDir::cleanPath(QUrl(image).path()).section(u'/', -1);
            picture = QUrl(image);
        }
        const auto known = std::find_if(m_wallpapers.cbegin(), m_wallpapers.cend(), [&](const QVariant &one) {
            return one.toMap().value(u"id"_s) == id;
        });
        // A film without a name is the first one.
        const bool first = plugin == Films && id.isEmpty() && !m_wallpapers.isEmpty();
        m_wallpaper = first ? m_wallpapers.first().toMap().value(u"id"_s).toString() : known == m_wallpapers.cend() ? QString() : id;
        m_picture = picture.isLocalFile() && QFileInfo(picture.toLocalFile()).isFile() ? picture : QUrl();
        Q_EMIT wallpaperChanged();
    });
}

void LookPage::chooseWallpaper(const QString &id)
{
    const bool film = id.startsWith("film:"_L1);
    const QVariantMap what = film ? QVariantMap{{u"Film"_s, id.mid(5)}, {u"Moving"_s, true}}
                                  : QVariantMap{{u"Image"_s, QUrl::fromLocalFile(Pictures + id + u'/').toString()}};
    const qsizetype screens = qGuiApp->screens().size();
    for (uint screen = 0; screen < screens; ++screen) {
        QDBusMessage tell = QDBusMessage::createMethodCall(Plasma, Shell, ShellInterface, u"setWallpaper"_s);
        tell << (film ? Films : u"org.kde.image"_s) << what << screen;
        QDBusConnection::sessionBus().asyncCall(tell);
    }
    readWallpaper();
}

#include "lookpage.moc"
