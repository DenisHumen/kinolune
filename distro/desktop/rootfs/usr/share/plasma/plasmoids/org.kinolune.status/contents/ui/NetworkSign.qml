// SPDX-License-Identifier: MPL-2.0
import QtQuick

import org.kde.kirigami as Kirigami

import org.kinolune.panel

// Cable, Wi-Fi with its strength, or no network.
Row {
    id: sign

    property var network: null

    WifiSign {
        visible: sign.network?.wifi ?? false
        strength: sign.network?.strength ?? 0
    }
    Glyph {
        visible: !(sign.network?.wifi ?? false)
        name: sign.network?.wired ? "wired" : "offline"
        size: 20
        opacity: sign.network?.connecting ? 0.5 : 1
    }
}
