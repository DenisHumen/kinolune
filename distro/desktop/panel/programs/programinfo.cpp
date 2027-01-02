// SPDX-License-Identifier: MPL-2.0
#include "programinfo.h"

#include <KDesktopFile>
#include <KIO/ApplicationLauncherJob>
#include <KIO/Global>
#include <KNotificationJobUiDelegate>
#include <KService>
#include <KServiceAction>

#include <PlasmaActivities/Stats/Query>
#include <PlasmaActivities/Stats/ResultSet>
#include <PlasmaActivities/Stats/Terms>

#include <QFileInfo>

using namespace Qt::StringLiterals;

static KService::Ptr service(const QUrl &launcher)
{
    if (launcher.scheme() == "applications"_L1) {
        const KService::Ptr found = KService::serviceByMenuId(launcher.path());
        return found ? found : KService::serviceByStorageId(launcher.path());
    }
    return launcher.isLocalFile() && KDesktopFile::isDesktopFile(launcher.toLocalFile()) ? KService::serviceByDesktopPath(launcher.toLocalFile()) : KService::Ptr();
}

static void start(KIO::ApplicationLauncherJob *job)
{
    // What fails is told in a notice, not in a window of the panel.
    auto *delegate = new KNotificationJobUiDelegate;
    delegate->setAutoErrorHandlingEnabled(true);
    job->setUiDelegate(delegate);
    job->start();
}

QVariantList ProgramInfo::actions(const QUrl &launcher) const
{
    QVariantList list;
    if (const KService::Ptr program = service(launcher)) {
        const QList<KServiceAction> actions = program->actions();
        for (const KServiceAction &action : actions) {
            if (!action.noDisplay() && !action.isSeparator()) {
                list << QVariantMap{{u"text"_s, action.text()}, {u"icon"_s, action.icon()}, {u"id"_s, action.name()}};
            }
        }
    }
    return list;
}

QVariantList ProgramInfo::recent(const QUrl &launcher, int most) const
{
    using namespace KActivities::Stats;
    using namespace KActivities::Stats::Terms;
    QVariantList list;
    const KService::Ptr program = service(launcher);
    if (!program) {
        return list;
    }
    const ResultSet results(UsedResources | RecentlyUsedFirst | Agent(program->desktopEntryName()) | Type::any() | Activity::current() | Limit(most * 2));
    for (const auto &result : results) {
        const QUrl url = result.url();
        // A file that is gone would only end in an error.
        if (list.size() >= most || !url.isValid() || (url.isLocalFile() && !QFileInfo::exists(url.toLocalFile()))) {
            continue;
        }
        list << QVariantMap{{u"text"_s, url.fileName().isEmpty() ? url.toDisplayString(QUrl::PreferLocalFile) : url.fileName()},
                            {u"icon"_s, KIO::iconNameForUrl(url)},
                            {u"url"_s, url}};
    }
    return list;
}

bool ProgramInfo::has(const QUrl &launcher) const
{
    return bool(service(launcher));
}

void ProgramInfo::run(const QUrl &launcher, const QString &name) const
{
    const KService::Ptr program = service(launcher);
    if (!program) {
        return;
    }
    if (name.isEmpty()) {
        start(new KIO::ApplicationLauncherJob(program));
        return;
    }
    const QList<KServiceAction> actions = program->actions();
    for (const KServiceAction &action : actions) {
        if (action.name() == name) {
            start(new KIO::ApplicationLauncherJob(action));
            return;
        }
    }
}

void ProgramInfo::open(const QUrl &launcher, const QUrl &file) const
{
    if (const KService::Ptr program = service(launcher)) {
        auto *job = new KIO::ApplicationLauncherJob(program);
        job->setUrls({file});
        start(job);
    }
}

bool ProgramInfo::isProgram(const QUrl &file) const
{
    return file.isLocalFile() && KDesktopFile::isDesktopFile(file.toLocalFile()) && KDesktopFile(file.toLocalFile()).hasApplicationType();
}
