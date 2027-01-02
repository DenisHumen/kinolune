// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Controls as Controls

import org.kde.kcmutils as KCM
import org.kde.kirigami as Kirigami

import org.kinolune.panel

import "words.js" as Words

KCM.SimpleKCM {
    property alias cfg_showUnfinished: unfinished.checked
    property alias cfg_showPlaying: playing.checked

    function say(key) { return Speech.say(Words.words, Qt.locale().name, key); }

    Kirigami.FormLayout {
        Controls.CheckBox {
            id: unfinished
            text: say("showUnfinished")
        }
        Controls.CheckBox {
            id: playing
            text: say("showPlaying")
        }
    }
}
