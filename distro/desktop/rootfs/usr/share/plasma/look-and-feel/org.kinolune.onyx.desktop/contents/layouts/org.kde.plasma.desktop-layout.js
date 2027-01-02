// SPDX-License-Identifier: MPL-2.0
//
// The first desktop of a new user (DIST-042, DSN-023, DSN-078): one floating panel at the bottom.
// Left the menu and the film, in the middle the programs, right the state of the computer, the
// clock and the way back to the television. Plasma runs this once; the panel of a person who has
// one already stays as it is.

// Applets of ours that are finished. One that is not here, or not in the image, leaves its place
// to the stock one.
var finished = [
    // "org.kinolune.launcher",
    // "org.kinolune.film",
    // "org.kinolune.tasks",
    "org.kinolune.status",
    "org.kinolune.clock",
    "org.kinolune.tvmode"
];
function ours(id) {
    return finished.indexOf(id) >= 0 && knownWidgetTypes.indexOf(id) >= 0;
}

// Our panel places the same applets by the chosen view (DSN-079); without it the stock one does.
var panel = knownPanelTypes.indexOf("org.kinolune.panel") >= 0 ? new Panel("org.kinolune.panel") : new Panel;
panel.location = "bottom";
panel.height = 56;
panel.floating = true;

if (ours("org.kinolune.launcher")) {
    panel.addWidget("org.kinolune.launcher");
} else {
    var menu = panel.addWidget("org.kde.plasma.kickoff");
    menu.currentConfigGroup = ["General"];
    menu.writeConfig("icon", "kinolune-launcher");
}
// Nothing stock for this place: what plays is in the tray as well.
if (ours("org.kinolune.film")) {
    panel.addWidget("org.kinolune.film");
}

panel.addWidget("org.kde.plasma.panelspacer");

var tasks;
if (ours("org.kinolune.tasks")) {
    tasks = panel.addWidget("org.kinolune.tasks");
    tasks.currentConfigGroup = ["General"];
} else {
    tasks = panel.addWidget("org.kde.plasma.icontasks");
    tasks.currentConfigGroup = ["General"];
    // The list makes a cell as wide as the panel is high, 56, plus the side margins of our
    // widgets/tasks.svg (4) times this number: 52, the step of the design.
    tasks.writeConfig("iconSpacing", -1);
}
// The terminal is in the menu (the decision of DSN-078).
tasks.writeConfig("launchers", [
    "applications:app.kinolune.desktop",
    "applications:org.mozilla.firefox.desktop",
    "applications:org.kde.dolphin.desktop",
    "applications:org.kde.discover.desktop",
    "applications:systemsettings.desktop"
].filter(function (name) {
    return applicationExists(name.slice("applications:".length));
}));

panel.addWidget("org.kde.plasma.panelspacer");

if (ours("org.kinolune.status")) {
    panel.addWidget("org.kinolune.status").globalShortcut = "Meta+A";
}
// Ours needs the tray of Plasma behind it (programs of other people, notices, the clipboard): our
// panel keeps it out of sight, and shows it when our block does not load. One row of 22, as long
// as the cell is lower than 52: the panel is 56, 4 above and below.
var tray = panel.addWidget("org.kde.plasma.systemtray");
tray.currentConfigGroup = ["General"];
tray.writeConfig("scaleIconsToFit", false);
tray.writeConfig("iconSpacing", 3); // a step of 34, as between the signs of the design

if (ours("org.kinolune.clock")) {
    panel.addWidget("org.kinolune.clock").globalShortcut = "Meta+N";
} else {
    var clock = panel.addWidget("org.kde.plasma.digitalclock");
    clock.currentConfigGroup = ["Appearance"];
    // The size comes from the height of the panel. A size in points would be counted from the
    // real size of the screen, and on a television the clock would be tiny.
    clock.writeConfig("autoFontAndSize", true);
    clock.writeConfig("dateDisplayFormat", 2);
    clock.writeConfig("dateFormat", "custom");
    clock.writeConfig("customDateFormat", "ddd, d MMM");
}
if (ours("org.kinolune.tvmode")) {
    panel.addWidget("org.kinolune.tvmode");
}

var all = desktops();
for (var i = 0; i < all.length; i++) {
    all[i].wallpaperPlugin = "org.kde.image";
    all[i].currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
    all[i].writeConfig("Image", "file:///usr/share/wallpapers/Kinolune/");
}
