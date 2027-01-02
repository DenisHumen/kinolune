// SPDX-License-Identifier: MPL-2.0
//
// Meta+1 to Meta+9 for the programs of the panel. The names are those of the stock list of Plasma,
// so keys that a person has set go on working, whichever list stands in the panel.
#pragma once

#include <QObject>
#include <QtQml/qqmlregistration.h>

class ProgramKeys : public QObject
{
    Q_OBJECT
    QML_ELEMENT

public:
    explicit ProgramKeys(QObject *parent = nullptr);
    ~ProgramKeys() override;

Q_SIGNALS:
    void asked(int place); // from 0
};
