// SPDX-License-Identifier: MPL-2.0
//
// "Kinolune look" in System Settings (DSN-079): the panel, its glass, dark or light, the wallpaper.
// A press counts at once, the real panel under this window is the best picture of it.
import QtQuick
import QtQuick.Controls as QQC2
import QtQuick.Layouts

import org.kde.kcmutils as KCM
import org.kde.kirigami as Kirigami

import org.kinolune.glass
import org.kinolune.panel

import "words.js" as Words

KCM.SimpleKCM {
    id: page

    function say(key, ...values) { return Speech.say(Words.words, Qt.locale().name, key, ...values); }
    function named(wallpaper) {
        if (!wallpaper.id.startsWith("film:")) {
            return wallpaper.name;
        }
        return say("film", wallpaper.name in Words.words ? say(wallpaper.name) : wallpaper.name);
    }
    readonly property var wallpaper: kcm.wallpapers.find(w => w.id === kcm.wallpaper)
        ?? (String(kcm.picture) !== "" ? { dark: kcm.picture, light: kcm.picture } : null)
    readonly property bool dark: Look.dark(Kirigami.Theme.textColor)

    component Heading: PanelText {
        role: "heading"
        Layout.topMargin: 12
        Accessible.role: Accessible.Heading
        Accessible.name: text
    }
    component Note: PanelText {
        role: "body"
        Layout.fillWidth: true
        wrapMode: Text.Wrap
        color: Look.second(Kirigami.Theme.textColor)
    }
    component Choices: GridLayout {
        property int most: 2
        property real least: 200
        Layout.fillWidth: true
        Layout.margins: 4
        columns: Math.max(1, Math.min(most, Math.floor((width + columnSpacing) / (least + columnSpacing))))
        columnSpacing: 20
        rowSpacing: 16
    }

    Item {
        implicitHeight: column.implicitHeight + 40
        ColumnLayout {
            id: column
            y: 16
            width: Math.min(parent.width - 32, 800)
            anchors.horizontalCenter: parent.horizontalCenter
            spacing: 12

            Kirigami.InlineMessage {
                Layout.fillWidth: true
                visible: !kcm.panel
                text: page.say("notOurs")
            }
            Heading { text: page.say("view"); Layout.topMargin: 0 }
            Choices {
                least: 260
                Repeater {
                    model: PanelSettings.views
                    Choice {
                        id: view
                        required property var modelData
                        text: modelData.name
                        note: modelData.comment
                        pictureHeight: Math.round(width * 0.38)
                        checked: PanelSettings.view === modelData.id
                        enabled: kcm.panel
                        onClicked: {
                            shown.play(PanelSettings.view);
                            PanelSettings.view = modelData.id;
                        }
                        // The way the panel would go, under the pointer.
                        onHoveredChanged: if (hovered) shown.play(PanelSettings.view)
                        onVisualFocusChanged: if (visualFocus) shown.play(PanelSettings.view)
                        Rounded {
                            anchors.fill: parent
                            ViewPicture {
                                id: shown
                                anchors.fill: parent
                                views: PanelSettings.views
                                viewId: view.modelData.id
                                glass: PanelSettings.matter
                                pace: PanelSettings.pace
                                wallpaper: (page.dark ? page.wallpaper?.dark : page.wallpaper?.light) ?? ""
                            }
                        }
                    }
                }
            }

            Heading { text: page.say("glass") }
            Choices {
                most: 4
                least: 130
                Repeater {
                    model: ["auto", "clear", "matte", "solid"]
                    Choice {
                        required property string modelData
                        text: page.say(modelData)
                        pictureHeight: 84
                        checked: PanelSettings.glass === modelData
                        enabled: kcm.panel
                        onClicked: PanelSettings.glass = modelData
                        GlassPicture {
                            anchors.fill: parent
                            glass: ({ auto: PanelSettings.best, clear: 2, matte: 1, solid: 0 })[parent.parent.modelData]
                        }
                    }
                }
            }
            Note {
                readonly property int wanted: ({ auto: 2, clear: 2, matte: 1, solid: 0 })[PanelSettings.glass] ?? 2
                text: wanted > PanelSettings.matter ? page.say(PanelSettings.matter === 1 ? "gotMatte" : "gotSolid") : page.say("under")
            }

            Heading { text: page.say("look") }
            Note {
                visible: kcm.look === ""
                text: page.say("foreign")
            }
            Choices {
                most: 3
                least: 180
                Repeater {
                    model: ["dark", "light", "auto"]
                    Choice {
                        id: look
                        required property string modelData
                        text: page.say(modelData === "auto" ? "byTime" : modelData)
                        pictureHeight: Math.round(width * 0.5)
                        checked: kcm.look === modelData
                        onClicked: kcm.chooseLook(modelData)
                        LookPicture {
                            anchors.fill: parent
                            dark: look.modelData === "dark"
                            wallpaper: page.wallpaper
                        }
                        Item {
                            // Half of a day.
                            visible: look.modelData === "auto"
                            width: parent.width / 2
                            height: parent.height
                            clip: true
                            LookPicture {
                                width: look.width
                                height: parent.height
                                wallpaper: page.wallpaper
                            }
                        }
                    }
                }
            }

            Heading { text: page.say("wallpaper") }
            Choices {
                most: 3
                least: 180
                Repeater {
                    model: kcm.wallpapers
                    Choice {
                        id: wall
                        required property var modelData
                        text: page.named(modelData)
                        pictureHeight: Math.round(width * 9 / 16)
                        checked: kcm.wallpaper === modelData.id
                        onClicked: kcm.chooseWallpaper(modelData.id)
                        Rounded {
                            anchors.fill: parent
                            Image {
                                anchors.fill: parent
                                source: page.dark ? wall.modelData.dark : wall.modelData.light
                                sourceSize: Qt.size(Math.ceil(width * Screen.devicePixelRatio), 0)
                                fillMode: Image.PreserveAspectCrop
                                asynchronous: true
                            }
                        }
                    }
                }
            }
            QQC2.Button {
                text: page.say("other")
                icon.name: "preferences-desktop-wallpaper"
                onClicked: KCM.KCMLauncher.openSystemSettings("kcm_wallpaper")
            }
        }
    }
}
