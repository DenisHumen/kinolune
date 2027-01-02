// SPDX-License-Identifier: MPL-2.0
pragma ComponentBehavior: Bound

import QtQuick

import org.kde.kirigami as Kirigami

// The people of this computer, side by side; one of them is in the middle.
ListView {
    id: view

    readonly property string selectedUser: currentItem ? (currentItem as UserDelegate).userName : ""
    readonly property int userItemWidth: constrainText ? 112 : 320
    readonly property int userItemHeight: constrainText ? 152 : 142
    readonly property bool constrainText: count > 1
    property real fontSize: Kirigami.Theme.defaultFont.pointSize + 2

    signal userSelected()

    implicitHeight: userItemHeight
    activeFocusOnTab: true
    clip: true
    orientation: ListView.Horizontal
    boundsBehavior: Flickable.StopAtBounds
    interactive: count > 1
    highlightRangeMode: ListView.StrictlyEnforceRange
    preferredHighlightBegin: (width - userItemWidth) / 2
    preferredHighlightEnd: preferredHighlightBegin + userItemWidth
    highlightMoveDuration: Kirigami.Units.longDuration

    delegate: UserDelegate {
        required property int index
        required property string icon
        required property string realName
        required property var model

        width: view.userItemWidth
        height: view.userItemHeight
        isCurrent: ListView.isCurrentItem
        constrainText: view.constrainText
        fontSize: view.fontSize
        avatarPath: icon || ""
        iconSource: model.iconName || ""
        needsPassword: model.needsPassword ?? true
        userName: model.name ?? ""
        name: {
            const person = realName || model.name || "";
            if (model.vtNumber === undefined || model.vtNumber < 0) {
                return person;
            }
            return model.session ? person : i18ndc("plasma_lookandfeel_org.kde.lookandfeel", "Nobody logged in on that session", "Unused");
        }
        onClicked: {
            view.currentIndex = index;
            view.userSelected();
        }
    }

    Keys.onEscapePressed: userSelected()
    Keys.onEnterPressed: userSelected()
    Keys.onReturnPressed: userSelected()
}
