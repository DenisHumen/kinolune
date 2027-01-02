// SPDX-License-Identifier: MPL-2.0
#include "statefile.h"

#include <QFile>
#include <QFileInfo>
#include <QJsonDocument>
#include <QJsonObject>
#include <QStandardPaths>

using namespace Qt::StringLiterals;

StateFile::StateFile(QObject *parent)
    : QObject(parent)
{
    // A film writes a picture, a list and a state one after another: one reading for all.
    m_soon.setSingleShot(true);
    m_soon.setInterval(50);
    connect(&m_soon, &QTimer::timeout, this, &StateFile::read);
    connect(&m_watcher, &QFileSystemWatcher::directoryChanged, &m_soon, qOverload<>(&QTimer::start));
}

void StateFile::setPath(const QString &path)
{
    if (path != m_path) {
        m_path = path;
        Q_EMIT pathChanged();
        read();
    }
}

void StateFile::follow()
{
    // The app makes its folder at the first start: until then the nearest one above it.
    QString folder = QFileInfo(QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation) + u'/' + m_path).path();
    while (!QFileInfo(folder).isDir() && folder.size() > 1) {
        folder = QFileInfo(folder).path();
    }
    const QStringList now = m_watcher.directories();
    if (now != QStringList{folder}) {
        if (!now.isEmpty()) {
            m_watcher.removePaths(now);
        }
        m_watcher.addPath(folder);
    }
}

void StateFile::read()
{
    follow();
    QVariantMap content;
    QFile file(QStandardPaths::writableLocation(QStandardPaths::GenericStateLocation) + u'/' + m_path);
    // Our app writes some hundred bytes. What is larger is not its file.
    if (file.size() < 1 << 20 && file.open(QIODevice::ReadOnly)) {
        content = QJsonDocument::fromJson(file.readAll()).object().toVariantMap();
        if (content.value(u"version"_s).toInt() != m_version) {
            content.clear();
        }
    }
    if (!m_known || content != m_content) {
        m_known = true;
        m_content = content;
        Q_EMIT contentChanged();
    }
}
