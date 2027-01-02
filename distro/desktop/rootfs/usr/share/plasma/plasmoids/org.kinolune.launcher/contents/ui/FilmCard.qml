// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// A film to go on with: its picture with how much is seen, the title and what is left.
Touchable {
    id: card

    required property var film // of BackendFilms.qml
    property string remains
    readonly property string second: [film.line, remains].filter(t => t !== "").join(" · ")

    name: film.title
    description: second
    height: art.height + 42
    well.visible: false

    Item {
        id: art
        width: parent.width
        height: Math.round(width * 9 / 16)

        Picture {
            anchors.fill: parent
            radius: Look.innerRadius
            source: card.film.picture
            signSize: 32
        }
        // Over a picture the colours are those of the player, not of the theme.
        Rectangle {
            anchors.fill: parent
            radius: Look.innerRadius
            color: card.containsPress ? "#33000000" : card.containsMouse ? "#1AF4F4F5" : "transparent"
        }
        Rectangle {
            anchors { left: parent.left; right: parent.right; bottom: parent.bottom; margins: 8 }
            visible: card.film.part > 0
            height: 4
            radius: 2
            color: "#61F4F4F5"
            Rectangle {
                width: Math.max(4, parent.width * card.film.part)
                height: 4
                radius: 2
                color: "#F4F4F5"
            }
        }
        Rectangle {
            anchors.fill: parent
            anchors.margins: -4
            radius: Look.innerRadius + 4
            visible: card.activeFocus
            color: "transparent"
            border.width: 2
            border.color: Kirigami.Theme.textColor
        }
    }
    PanelText {
        y: art.height + 8
        width: parent.width
        text: card.film.title
    }
    PanelText {
        y: art.height + 26
        width: parent.width
        role: "second"
        text: card.second
    }
}
