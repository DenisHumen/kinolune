// SPDX-License-Identifier: MPL-2.0
// PLAY-APL-013: a source target in front of the binary frameworks. Xcode does
// not reliably link a product made only of binary targets when it comes in
// transitively (pa_player_apple -> AlphaPlayerKit -> MPVLGPL): the app then
// misses every mpv_* symbol. Depending on this target links all of them.
@_exported import Libmpv
