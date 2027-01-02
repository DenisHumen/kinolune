// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts
import QtQuick.Window

import org.kde.kirigami as Kirigami
import org.kde.plasma.plasmoid

import org.kinolune.panel

// The popup of the state: one page with everything, and lists that open in its place, so the
// window neither jumps nor is followed by another.
PopupFrame {
    id: popup

    required property var applet
    readonly property var backends: applet.backends
    property string page: "" // "" is the first one
    property var failure: "" // what the network said last

    // As high as the first page, and a list not less than 400; what the screen has no room for scrolls.
    readonly property real most: Math.max(240, (Plasmoid.containment?.availableScreenRect.height ?? 1000) - 16 - 32)
    readonly property real high: Math.min(most, page === "" ? main.implicitHeight : Math.max(main.implicitHeight, 400))

    contentWidth: 360
    focus: true
    Keys.onEscapePressed: event => {
        if (page !== "") {
            go("");
        } else {
            event.accepted = false;
        }
    }
    Keys.onDownPressed: nextItemInFocusChain(true)?.forceActiveFocus(Qt.TabFocusReason)

    function say(key, ...values) { return applet.say(key, ...values); }
    function go(name) {
        page = name;
        if (name !== "") {
            pages.setSource(name + "Page.qml", { host: popup });
        }
        flick.contentY = -4;
        popup.forceActiveFocus();
        fade.restart();
    }
    function close() { applet.expanded = false; }
    function settings(name) {
        backends.session.settings(name);
        close();
    }
    function time(date) { return date.toLocaleTimeString(Qt.locale(), Locale.ShortFormat); }

    Connections {
        target: popup.applet
        function onExpandedChanged() {
            if (popup.applet.expanded) {
                popup.backends.server?.ask();
            } else {
                popup.page = "";
                popup.failure = "";
                flick.contentY = -4;
            }
        }
    }
    Component.onCompleted: backends.server?.ask()

    Item {
        Layout.fillWidth: true
        Layout.preferredHeight: popup.high

        // A little wider than the content, or the ring of the keyboard would be cut at the sides.
        Flickable {
            id: flick
            anchors.fill: parent
            anchors.margins: -4
            leftMargin: 4; rightMargin: 4; topMargin: 4; bottomMargin: 4
            contentWidth: 360
            contentHeight: popup.page === "" ? main.implicitHeight : Math.max(popup.high, pages.item?.implicitHeight ?? 0)
            boundsBehavior: Flickable.StopAtBounds
            flickableDirection: Flickable.VerticalFlick
            clip: true

            Item {
                id: sheet
                width: 360
                height: flick.contentHeight

                MainPage {
                    id: main
                    width: parent.width
                    visible: popup.page === ""
                    host: popup
                }
                Loader {
                    id: pages
                    width: parent.width
                    height: parent.height
                    active: popup.page !== ""
                }
            }
            // The keyboard takes the page along.
            readonly property Item held: Window.activeFocusItem
            onHeldChanged: {
                let up = held;
                while (up && up !== sheet) { up = up.parent; }
                if (up && contentHeight > height - 8) {
                    const y = held.mapToItem(sheet, 0, 0).y;
                    contentY = Math.max(-4, Math.min(contentHeight + 4 - height, Math.min(y - 8, Math.max(contentY, y + held.height + 8 - height))));
                }
            }
        }
        Rectangle { // where the page is, when it is longer than the popup
            visible: flick.contentHeight > flick.height
            anchors.right: parent.right
            anchors.rightMargin: -6
            y: flick.visibleArea.yPosition * parent.height
            width: 3
            height: flick.visibleArea.heightRatio * parent.height
            radius: 1.5
            color: Qt.alpha(Kirigami.Theme.textColor, 0.32)
        }
    }
    NumberAnimation { id: fade; target: sheet; property: "opacity"; from: Kirigami.Units.shortDuration > 1 ? 0.2 : 1; to: 1; duration: Kirigami.Units.shortDuration }
}
