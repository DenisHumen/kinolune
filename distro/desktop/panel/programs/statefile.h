// SPDX-License-Identifier: MPL-2.0
//
// A JSON file of the app in $XDG_STATE_HOME, read again whenever it is replaced, appears or goes
// away. The folder is watched and not the file: the app renames a new file over the old one.
#pragma once

#include <QFileSystemWatcher>
#include <QObject>
#include <QTimer>
#include <QVariant>
#include <QtQml/qqmlregistration.h>

class StateFile : public QObject
{
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QString path READ path WRITE setPath NOTIFY pathChanged) // kinolune/continue.json
    Q_PROPERTY(int version MEMBER m_version NOTIFY pathChanged) // with another one the file does not count
    Q_PROPERTY(QVariantMap content READ content NOTIFY contentChanged) // empty: there is no such file
    Q_PROPERTY(bool known READ known NOTIFY contentChanged) // it has been looked for

public:
    explicit StateFile(QObject *parent = nullptr);

    QString path() const { return m_path; }
    void setPath(const QString &path);
    QVariantMap content() const { return m_content; }
    bool known() const { return m_known; }

Q_SIGNALS:
    void pathChanged();
    void contentChanged();

private:
    void read();
    void follow();

    QString m_path;
    int m_version = 1;
    QVariantMap m_content;
    bool m_known = false;
    QFileSystemWatcher m_watcher;
    QTimer m_soon;
};
