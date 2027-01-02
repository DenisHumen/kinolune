// SPDX-License-Identifier: MPL-2.0
#pragma once

#include <QList>
#include <QObject>
#include <QPointer>
#include <QStringList>
#include <QVideoSink>
#include <QtQml/qqmlregistration.h>

namespace KScreen
{
class Dpms;
}

// Hands every picture of one video sink to others, so that several screens live on one decoder.
class FrameShare : public QObject {
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QVideoSink *from READ from WRITE setFrom NOTIFY fromChanged)
    Q_PROPERTY(QList<QVideoSink *> to READ to WRITE setTo NOTIFY toChanged)

public:
    using QObject::QObject;
    QVideoSink *from() const { return m_from; }
    void setFrom(QVideoSink *sink);
    QList<QVideoSink *> to() const;
    void setTo(const QList<QVideoSink *> &sinks);

Q_SIGNALS:
    void fromChanged();
    void toChanged();

private:
    void hand(const QVideoFrame &frame) const;
    QPointer<QVideoSink> m_from;
    QList<QPointer<QVideoSink>> m_to;
};

// What the graphics card decodes by itself, asked once through VA-API: 4K, 10 bit.
class Hardware : public QObject {
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(bool av1 READ av1 CONSTANT)
    Q_PROPERTY(bool vp9 READ vp9 CONSTANT)

public:
    explicit Hardware(QObject *parent = nullptr);
    bool av1() const { return m_av1; }
    bool vp9() const { return m_vp9; }

private:
    bool m_av1 = false;
    bool m_vp9 = false;
};

// The names of the screens that are off to save power. KWin tells it to everybody who asks
// (org_kde_kwin_dpms); QML has no way to.
class ScreenPower : public QObject {
    Q_OBJECT
    QML_ELEMENT
    Q_PROPERTY(QStringList off READ off NOTIFY offChanged)

public:
    explicit ScreenPower(QObject *parent = nullptr);
    QStringList off() const { return m_off; }

Q_SIGNALS:
    void offChanged();

private:
    KScreen::Dpms *m_dpms;
    QStringList m_off;
};
