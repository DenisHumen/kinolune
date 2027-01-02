// SPDX-License-Identifier: MPL-2.0
//
// What a person chose for the panel (DSN-079): the view and the glass. One truth for every panel,
// the group [Panel] of ~/.config/kinolunedesktoprc; the D-Bus object org.kinolune.Panel writes it.
#pragma once

#include <KConfigWatcher>
#include <KSharedConfig>

#include <QDBusContext>
#include <QJSValue>
#include <QObject>
#include <QVariantList>
#include <QtQml/qqmlregistration.h>

class PanelSettings : public QObject, protected QDBusContext
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON
    Q_CLASSINFO("D-Bus Interface", "org.kinolune.Panel")
    Q_PROPERTY(QString view READ view WRITE chooseView NOTIFY changed)
    Q_PROPERTY(QString glass READ glass WRITE chooseGlass NOTIFY changed)
    // 2 clear, 1 matte, 0 solid: what the choice comes to on this computer.
    Q_PROPERTY(int matter READ matter NOTIFY changed)
    Q_PROPERTY(int best READ best NOTIFY changed) // and what the automatic choice comes to
    Q_PROPERTY(bool blur READ blur NOTIFY changed)
    // {id, name, comment, source} of every view, the whole panel first.
    Q_PROPERTY(QVariantList views READ views NOTIFY viewsChanged)
    // Tests only: the motion so many times slower, for pictures.
    Q_PROPERTY(qreal pace READ pace CONSTANT)

public:
    explicit PanelSettings(QObject *parent = nullptr);

    QString view() const;
    QString glass() const;
    int matter() const;
    int best() const;
    bool blur() const;
    QVariantList views() const { return m_views; }
    qreal pace() const;

    void chooseView(const QString &id) { setView(id); }
    void chooseGlass(const QString &glass) { setGlass(glass); }

public Q_SLOTS:
    Q_SCRIPTABLE bool setView(const QString &id);
    Q_SCRIPTABLE bool setGlass(const QString &glass); // auto, clear, matte, solid
    Q_SCRIPTABLE QString getView() const { return view(); }
    Q_SCRIPTABLE QString getGlass() const { return glass(); }
    Q_SCRIPTABLE int getMatter() const { return matter(); }
    Q_SCRIPTABLE QStringList listViews() const;
    Q_SCRIPTABLE void findViews(); // after a view was put in or taken out

Q_SIGNALS:
    Q_SCRIPTABLE void changed();
    void viewsChanged();

private:
    void write(const QString &key, const QString &value);

    KSharedConfig::Ptr m_config;
    KConfigWatcher::Ptr m_watcher;
    QVariantList m_views;
};
