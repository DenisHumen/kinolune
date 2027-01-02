// SPDX-License-Identifier: MPL-2.0
//
// What a program offers in its menu: the actions of its desktop file ("New private window") and
// the files it had open last.
#pragma once

#include <QObject>
#include <QUrl>
#include <QVariantList>
#include <QtQml/qqmlregistration.h>

class ProgramInfo : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    QML_SINGLETON

public:
    using QObject::QObject;

    // launcher: applications:NAME.desktop or the path of a desktop file.
    Q_INVOKABLE QVariantList actions(const QUrl &launcher) const; // {text, icon, id}
    Q_INVOKABLE QVariantList recent(const QUrl &launcher, int most = 5) const; // {text, icon, url}
    Q_INVOKABLE bool has(const QUrl &launcher) const;
    Q_INVOKABLE void run(const QUrl &launcher, const QString &action = {}) const;
    Q_INVOKABLE void open(const QUrl &launcher, const QUrl &file) const;
    Q_INVOKABLE bool isProgram(const QUrl &file) const;
};
