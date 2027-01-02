// SPDX-License-Identifier: MPL-2.0
// Screens that show the same film at the same speed have one player, so one decoder.
pragma Singleton
import QtQuick

QtObject {
    id: players

    property var all: ({})

    function join(key: string, screen: Item): Player {
        const player = all[key] ?? (all[key] = component.createObject(players, {
            key: key
        }));
        player.screens = player.screens.concat([screen]);
        return player;
    }

    function leave(player: Player, screen: Item): void {
        player.screens = player.screens.filter(other => other !== screen);
        if (player.screens.length === 0) {
            delete all[player.key];
            player.destroy();
        }
    }

    readonly property Component component: Component {
        Player {}
    }
}
