// SPDX-License-Identifier: MPL-2.0
// Asked of plasmashell: the kind, the height and the applets of every panel, in one line.
var names = { "org.kde.plasma.panelspacer": "|" };
print("applets: " + panels().map(p => p.type + " " + p.height + " " + p.widgetIds.map(id => p.widgetById(id).type).map(t => names[t] || t.split(".").pop()).join(" ")).join("; ") + "\n");
