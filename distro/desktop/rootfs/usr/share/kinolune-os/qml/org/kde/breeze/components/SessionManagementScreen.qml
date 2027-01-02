// SPDX-License-Identifier: MPL-2.0
import QtQuick
import QtQuick.Layouts

import org.kde.kirigami as Kirigami

// The card with the person and the password, and the buttons of the computer
// below it. Plasma puts the field and what belongs to it inside.
FocusScope {
    id: root

    property alias notificationMessage: notice.text
    property alias actionItems: actions.children
    property alias actionItemsVisible: actions.visible
    property alias userListModel: list.model
    property alias userListCurrentIndex: list.currentIndex
    property alias userListCurrentItem: list.currentItem
    property alias userList: list
    property bool showUserList: true
    property real fontSize: Kirigami.Theme.defaultFont.pointSize + 2
    property Item authenticationTypeItem: null

    default property alias _children: inner.children

    // Plasma makes the page three units higher than the screen.
    readonly property real screenHeight: height - 3 * Kirigami.Units.gridUnit
    readonly property int pad: 28

    signal userSelected()

    function playHighlightAnimation() {
        highlight.start();
    }

    Rectangle {
        id: card

        readonly property real people: root.pad + list.height + 16

        anchors.horizontalCenter: parent.horizontalCenter
        // The middle is a little above the one of the screen; the head stays in
        // place when a message or the player makes the card longer.
        y: Math.max(12, Math.round(root.screenHeight * 0.45 - (people + 100) / 2 + 20))
        width: 368
        height: (root.showUserList ? people : root.pad) + body.height + root.pad
        radius: 24
        color: Look.plate
        border.width: 1
        border.color: Look.edge

        Behavior on height {
            NumberAnimation { duration: Look.quick; easing.type: Easing.OutCubic }
        }
    }

    // A child of the page: Plasma reads its place to put the clock above it.
    UserList {
        id: list
        visible: root.showUserList && y > 0
        anchors.horizontalCenter: card.horizontalCenter
        y: card.y + root.pad
        width: card.width - 2
        height: userItemHeight
        fontSize: root.fontSize
        onUserSelected: root.userSelected()
    }

    Item {
        id: body

        // Plasma leaves empty places in the layout (the player of music, for one);
        // only what can be seen makes the card longer.
        readonly property real used: {
            let end = 0;
            for (const item of inner.children) {
                // A Loader keeps the height of a thing that hides itself.
                if (item.visible && item.height > 0 && item.item?.visible !== false) {
                    end = Math.max(end, item.y + item.height);
                }
            }
            return end;
        }

        anchors.horizontalCenter: card.horizontalCenter
        y: card.y + (root.showUserList ? card.people : root.pad)
        width: 288
        height: inner.y + used + (notice.visible ? notice.height + 12 : 0)

        RowLayout {
            id: kind
            anchors.horizontalCenter: parent.horizontalCenter
            visible: root.authenticationTypeItem !== null && root.authenticationTypeItem.visible
            children: root.authenticationTypeItem ? [root.authenticationTypeItem] : []
        }

        ColumnLayout {
            id: inner
            y: kind.visible ? kind.height + 8 : 0
            width: parent.width
            spacing: 8
        }

        // Below the field it speaks about.
        Text {
            id: notice
            y: inner.y + body.used + 12
            width: parent.width
            visible: text.length > 0
            textFormat: Text.PlainText
            color: Look.warning
            font.family: Kirigami.Theme.defaultFont.family
            font.pointSize: Kirigami.Theme.defaultFont.pointSize
            horizontalAlignment: Text.AlignHCenter
            wrapMode: Text.Wrap
            Accessible.role: Accessible.AlertMessage
            Accessible.name: text

            SequentialAnimation {
                id: highlight
                NumberAnimation { target: notice; property: "opacity"; to: 0.3; duration: Look.quick }
                NumberAnimation { target: notice; property: "opacity"; to: 1; duration: Look.quick }
            }
        }
    }

    GridLayout {
        id: actions

        readonly property real row: {
            let sum = 0;
            for (const item of visibleChildren) {
                sum += item.implicitWidth + columnSpacing;
            }
            return sum;
        }

        anchors.horizontalCenter: card.horizontalCenter
        y: card.y + card.height + 28
        rowSpacing: 12
        columnSpacing: 12
        columns: row < root.width ? Math.max(1, visibleChildren.length) : 2
    }
}
