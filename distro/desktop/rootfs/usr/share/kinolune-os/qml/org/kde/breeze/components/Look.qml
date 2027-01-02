// SPDX-License-Identifier: MPL-2.0
pragma Singleton

import QtQuick

// These screens are dark on the light desktop too (docs/design/os-v3), so the
// colours do not come from the scheme of the person. Values: design/tokens, "onyx".
QtObject {
    readonly property color text: "#f4f4f5"
    readonly property color textSecondary: "#96969c"
    readonly property color textDate: "#c7c7cc"
    readonly property color plate: "#1f1f21"
    readonly property color disc: "#2a2a2d"
    readonly property color edge: "#1ff4f4f5"
    readonly property color onAccent: "#08080a"
    readonly property color warning: "#d9b36a"
    readonly property int quick: 120
}
