// SPDX-License-Identifier: MPL-2.0
// The small pictures of every view, as the settings show them (ViewPicture), on one sheet.
import QtQuick

import org.kde.kirigami as Kirigami
import org.kinolune.glass
import org.kinolune.panel

Window {
    visible: true
    width: 620
    height: 440
    title: "views"
    color: Kirigami.Theme.backgroundColor
    Column {
        x: 24
        y: 24
        spacing: 20
        Repeater {
            model: PanelSettings.views
            Column {
                required property var modelData
                spacing: 6
                ViewPicture { width: 560; height: 150; views: PanelSettings.views; viewId: modelData.id; glass: PanelSettings.matter }
                PanelText { text: modelData.name + " — " + modelData.comment }
            }
        }
    }
}
