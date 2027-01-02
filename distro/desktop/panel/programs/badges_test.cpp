// SPDX-License-Identifier: MPL-2.0
// What programs say and the files of the app, without a desktop.
#include "badges.h"
#include "statefile.h"

#include <QCoreApplication>
#include <QDir>
#include <QElapsedTimer>
#include <QFile>
#include <QTemporaryDir>

#include <cstdio>

using namespace Qt::StringLiterals;

static int s_bad = 0;
#define CHECK(what) \
    if (!(what)) { \
        std::fprintf(stderr, "%s:%d: %s\n", __FILE__, __LINE__, #what); \
        s_bad = 1; \
    }

template<typename Done>
static bool wait(Done done)
{
    QElapsedTimer time;
    time.start();
    while (!done() && time.elapsed() < 3000) {
        QCoreApplication::processEvents(QEventLoop::AllEvents, 20);
    }
    return done();
}

static void write(const QString &path, const QByteArray &text)
{
    QFile file(path + ".new"_L1);
    CHECK(file.open(QIODevice::WriteOnly));
    file.write(text);
    file.close();
    QFile::remove(path);
    CHECK(QFile::rename(path + ".new"_L1, path));
}

int main(int argc, char **argv)
{
    QTemporaryDir home;
    qputenv("XDG_STATE_HOME", home.path().toUtf8() + "/state");
    QCoreApplication app(argc, argv);

    Badges badges;
    const auto said = [&](const char *id, const char *key) { return badges.programs().value(QLatin1String(id)).toMap().value(QLatin1String(key)); };
    badges.take(u":1"_s, u"application://chat.desktop"_s, {{u"count"_s, 3}, {u"count-visible"_s, true}});
    CHECK(said("chat", "count").toInt() == 3);
    CHECK(said("chat", "progress").toDouble() == -1);
    badges.take(u":1"_s, u"application://chat.desktop"_s, {{u"count"_s, 4}}); // only what changed
    CHECK(said("chat", "count").toInt() == 4);
    badges.take(u":2"_s, u"application://chat.desktop"_s, {{u"progress"_s, 0.6251}, {u"progress-visible"_s, true}});
    CHECK(said("chat", "count").toInt() == 4);
    CHECK(said("chat", "progress").toDouble() == 0.63);
    badges.take(u":2"_s, u"application://chat.desktop"_s, {{u"progress"_s, qQNaN()}});
    CHECK(said("chat", "progress").toDouble() == 0);
    badges.forget(u":2"_s);
    CHECK(said("chat", "progress").toDouble() == -1);
    badges.take(u":1"_s, u"application://chat.desktop"_s, {{u"count"_s, qlonglong(1) << 40}});
    CHECK(said("chat", "count").toInt() == 1'000'000);
    badges.take(u":1"_s, u"application://chat.desktop"_s, {{u"count-visible"_s, false}});
    CHECK(badges.programs().isEmpty());

    StateFile file;
    file.setPath(u"kinolune/continue.json"_s);
    CHECK(file.known() && file.content().isEmpty());
    const QString folder = home.path() + "/state/kinolune"_L1;
    QDir().mkpath(folder); // the folder appears later than the panel
    write(folder + "/continue.json"_L1, R"({"version": 1, "titles": [{"title": "Sintel"}]})");
    const auto title = [&] { return file.content().value(u"titles"_s).toList().value(0).toMap().value(u"title"_s).toString(); };
    CHECK(wait([&] { return title() == "Sintel"_L1; }));
    write(folder + "/continue.json"_L1, R"({"version": 1, "titles": [{"title": "Spring"}]})");
    CHECK(wait([&] { return title() == "Spring"_L1; }));
    write(folder + "/continue.json"_L1, R"({"version": 2, "titles": [{"title": "Later"}]})");
    CHECK(wait([&] { return file.content().isEmpty(); }));
    write(folder + "/continue.json"_L1, R"({"version": 1, "titles": [{"title": "Spring"}]})");
    CHECK(wait([&] { return title() == "Spring"_L1; }));
    write(folder + "/continue.json"_L1, "{\"version\": 1, \"ti");
    CHECK(wait([&] { return file.content().isEmpty(); }));
    return s_bad;
}
