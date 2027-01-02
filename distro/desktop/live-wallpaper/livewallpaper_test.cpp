// SPDX-License-Identifier: MPL-2.0
#include "livewallpaper.h"

#include <QTest>
#include <QVideoFrame>
#include <QVideoFrameFormat>

class LiveWallpaperTest : public QObject {
    Q_OBJECT

    static QVideoFrame picture(int width)
    {
        return QVideoFrame(QVideoFrameFormat(QSize(width, 36), QVideoFrameFormat::Format_YUV420P10));
    }

private Q_SLOTS:
    void onePlayerManyScreens()
    {
        QVideoSink first, second, third;
        FrameShare share;
        first.setVideoFrame(picture(64));
        share.setFrom(&first);
        // A screen that comes later has the picture at once, also while the film rests.
        share.setTo({&second, &third});
        QCOMPARE(second.videoFrame(), first.videoFrame());
        QCOMPARE(third.videoFrame(), first.videoFrame());
        first.setVideoFrame(picture(128));
        QCOMPARE(second.videoSize(), QSize(128, 36));
        // The end of a film is an empty picture: the others keep their last one.
        first.setVideoFrame(QVideoFrame());
        QCOMPARE(second.videoSize(), QSize(128, 36));
        // The first never hands to itself, a screen that is gone is left out.
        share.setTo({&first});
        QVERIFY(share.to().isEmpty());
        auto *gone = new QVideoSink;
        share.setTo({gone, &third});
        delete gone;
        first.setVideoFrame(picture(32));
        QCOMPARE(third.videoSize(), QSize(32, 36));
        QCOMPARE(share.to().size(), 1);
    }

    void asksTheCardWithoutOne()
    {
        // In a build there is no graphics card: the answer is "nothing", not a crash.
        const Hardware hardware;
        if (QFile::exists(QStringLiteral("/dev/dri")))
            QSKIP("a graphics card is here");
        QVERIFY(!hardware.av1() && !hardware.vp9());
    }
};

QTEST_GUILESS_MAIN(LiveWallpaperTest)
#include "livewallpaper_test.moc"
