// SPDX-License-Identifier: MPL-2.0
//
// What the page "Kinolune look" of System Settings cannot ask from QML (DSN-079): dark or light and
// the wallpaper. Both stay settings of Plasma, in its own files; nothing of ours is kept. The view
// and the glass are in PanelSettings of org.kinolune.glass. Every choice counts at once.
#pragma once

#include <KConfigWatcher>
#include <KQuickConfigModule>
#include <KSharedConfig>

#include <QUrl>
#include <QVariantList>

class LookPage : public KQuickConfigModule
{
    Q_OBJECT
    // dark, light, auto by the time of the day, or nothing: a theme that is not ours.
    Q_PROPERTY(QString look READ look NOTIFY lookChanged)
    Q_PROPERTY(bool panel READ panel NOTIFY panelChanged) // ours runs, not the one of KDE
    // {id, name, dark, light}: pictures for either look; films come first.
    Q_PROPERTY(QVariantList wallpapers READ wallpapers CONSTANT)
    Q_PROPERTY(QString wallpaper READ wallpaper NOTIFY wallpaperChanged) // id, or nothing: another one
    Q_PROPERTY(QUrl picture READ picture NOTIFY wallpaperChanged) // of that other one

public:
    LookPage(QObject *parent, const KPluginMetaData &data);

    QString look() const;
    bool panel() const { return m_panel; }
    QVariantList wallpapers() const { return m_wallpapers; }
    QString wallpaper() const { return m_wallpaper; }
    QUrl picture() const { return m_picture; }

    Q_INVOKABLE void chooseLook(const QString &look);
    Q_INVOKABLE void chooseWallpaper(const QString &id);

Q_SIGNALS:
    void lookChanged();
    void panelChanged();
    void wallpaperChanged();

private Q_SLOTS:
    void readWallpaper();

private:
    void findWallpapers();

    KSharedConfig::Ptr m_config;
    KConfigWatcher::Ptr m_watcher;
    bool m_panel = false;
    QVariantList m_wallpapers;
    QString m_wallpaper;
    QUrl m_picture;
};
