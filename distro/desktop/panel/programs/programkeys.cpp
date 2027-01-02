// SPDX-License-Identifier: MPL-2.0
#include "programkeys.h"

#include <KGlobalAccel>

#include <QAction>
#include <QCoreApplication>
#include <QList>
#include <QLocale>

using namespace Qt::StringLiterals;

// With a panel on every screen the first one answers, as in Plasma.
static QList<ProgramKeys *> s_lists;

ProgramKeys::ProgramKeys(QObject *parent)
    : QObject(parent)
{
    s_lists.append(this);
    static bool once = false;
    if (once) {
        return;
    }
    once = true;
    const QString language = QLocale().name().left(2);
    const QString text = language == "ru"_L1 ? u"Программа %1 на панели"_s : language == "uk"_L1 ? u"Програма %1 на панелі"_s : u"Program %1 of the panel"_s;
    for (int i = 0; i < 10; ++i) {
        auto *action = new QAction(QCoreApplication::instance());
        action->setObjectName(u"activate task manager entry %1"_s.arg(i + 1));
        action->setText(text.arg(i + 1));
        const auto key = QKeySequence(Qt::META | Qt::Key(Qt::Key_1 + i));
        KGlobalAccel::setGlobalShortcut(action, i < 9 ? key : QKeySequence());
        connect(action, &QAction::triggered, action, [i] {
            if (!s_lists.isEmpty()) {
                Q_EMIT s_lists.first()->asked(i);
            }
        });
    }
}

ProgramKeys::~ProgramKeys()
{
    s_lists.removeAll(this);
}
