// SPDX-License-Identifier: MPL-2.0
#include "livewallpaper.h"

#include <KScreenDpms/Dpms>
#include <QDir>
#include <QScreen>
#include <QVideoFrame>

#include <fcntl.h>
#include <unistd.h>
#include <va/va.h>
#include <va/va_drm.h>

void FrameShare::setFrom(QVideoSink *sink)
{
    if (m_from == sink)
        return;
    if (m_from)
        disconnect(m_from, nullptr, this, nullptr);
    m_from = sink;
    // The decoder gives pictures from a thread of its own; here they come to the thread of the screens.
    if (sink) {
        connect(sink, &QVideoSink::videoFrameChanged, this, &FrameShare::hand);
        hand(sink->videoFrame());
    }
    Q_EMIT fromChanged();
}

QList<QVideoSink *> FrameShare::to() const
{
    QList<QVideoSink *> sinks;
    for (const auto &sink : m_to)
        if (sink)
            sinks << sink;
    return sinks;
}

void FrameShare::setTo(const QList<QVideoSink *> &sinks)
{
    m_to.clear();
    for (QVideoSink *sink : sinks)
        if (sink && sink != m_from)
            m_to << sink;
    if (m_from)
        hand(m_from->videoFrame());
    Q_EMIT toChanged();
}

void FrameShare::hand(const QVideoFrame &frame) const
{
    if (!frame.isValid())
        return;
    for (const auto &sink : m_to)
        if (sink)
            sink->setVideoFrame(frame);
}

namespace {

// Decodes this profile with 10 bits and at least 3840 points across.
bool decodes(VADisplay display, VAProfile profile)
{
    VAConfigAttrib wanted[] = {{VAConfigAttribRTFormat, 0}, {VAConfigAttribMaxPictureWidth, 0}};
    if (vaGetConfigAttributes(display, profile, VAEntrypointVLD, wanted, 2) != VA_STATUS_SUCCESS)
        return false;
    if (wanted[0].value == VA_ATTRIB_NOT_SUPPORTED || !(wanted[0].value & VA_RT_FORMAT_YUV420_10))
        return false;
    return wanted[1].value == VA_ATTRIB_NOT_SUPPORTED || wanted[1].value >= 3840;
}

}

Hardware::Hardware(QObject *parent)
    : QObject(parent)
{
    const QDir nodes(QStringLiteral("/dev/dri"));
    const auto names = nodes.entryList({QStringLiteral("renderD*")}, QDir::System, QDir::Name);
    for (const QString &name : names) {
        const int fd = open(qPrintable(nodes.filePath(name)), O_RDWR | O_CLOEXEC);
        if (fd < 0)
            continue;
        VADisplay display = vaGetDisplayDRM(fd);
        int major = 0, minor = 0;
        if (display) {
            vaSetInfoCallback(display, nullptr, nullptr);
            vaSetErrorCallback(display, nullptr, nullptr);
            if (vaInitialize(display, &major, &minor) == VA_STATUS_SUCCESS) {
                QList<VAProfile> profiles(vaMaxNumProfiles(display));
                int count = 0;
                if (vaQueryConfigProfiles(display, profiles.data(), &count) == VA_STATUS_SUCCESS) {
                    profiles.resize(count);
                    m_av1 = profiles.contains(VAProfileAV1Profile0) && decodes(display, VAProfileAV1Profile0);
                    m_vp9 = profiles.contains(VAProfileVP9Profile2) && decodes(display, VAProfileVP9Profile2);
                }
            }
            vaTerminate(display);
        }
        close(fd);
        // Qt takes the first card that answers as well.
        if (major)
            break;
    }
}

ScreenPower::ScreenPower(QObject *parent)
    : QObject(parent)
    , m_dpms(new KScreen::Dpms(this))
{
    connect(m_dpms, &KScreen::Dpms::modeChanged, this, [this](KScreen::Dpms::Mode mode, QScreen *screen) {
        if (!screen)
            return;
        const bool off = mode != KScreen::Dpms::On;
        if (off == m_off.contains(screen->name()))
            return;
        if (off)
            m_off << screen->name();
        else
            m_off.removeAll(screen->name());
        Q_EMIT offChanged();
    });
}
