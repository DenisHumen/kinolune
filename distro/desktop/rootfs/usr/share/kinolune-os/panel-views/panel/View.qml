// SPDX-License-Identifier: MPL-2.0
import org.kinolune.panel

// The whole panel (docs/design/os-v3/panel/README.md): it is the default of PanelView.
PanelView {
    zones: ({ left: ["menu", "film"], middle: ["tasks"], right: ["state", "clock", "tvmode"] })
    plates: []
    radius: 20
    cellRadius: 16
}
