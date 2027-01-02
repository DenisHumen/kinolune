// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Controls as Controls

import org.kde.kcmutils as KCM
import org.kde.kirigami as Kirigami

import org.kinolune.panel

import "words.js" as Words

KCM.SimpleKCM {
    property alias cfg_showOnlyCurrentDesktop: desktop.checked
    property alias cfg_showOnlyCurrentScreen: screen.checked
    property alias cfg_showToolTips: pictures.checked

    function say(key) { return Speech.say(Words.words, Qt.locale().name, key); }

    Kirigami.FormLayout {
        Controls.CheckBox {
            id: desktop
            text: say("onlyDesktop")
        }
        Controls.CheckBox {
            id: screen
            text: say("onlyScreen")
        }
        Controls.CheckBox {
            id: pictures
            text: say("showPictures")
        }
    }
}
