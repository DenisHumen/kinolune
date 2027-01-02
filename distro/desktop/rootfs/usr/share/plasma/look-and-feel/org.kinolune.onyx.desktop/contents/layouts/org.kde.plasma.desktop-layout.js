// SPDX-License-Identifier: MPL-2.0
//
// The first desktop of a new user (DIST-042, DSN-023): one floating panel at the
// bottom. Left the menu, in the middle the programs, right the state of the
// computer and the way back to the television.
var panel = new Panel;
panel.location = "bottom";
// From 52 on the tray would stand in two rows.
panel.height = 50;
panel.floating = true;

var menu = panel.addWidget("org.kde.plasma.kickoff");
menu.currentConfigGroup = ["General"];
menu.writeConfig("icon", "kinolune-launcher");

panel.addWidget("org.kde.plasma.panelspacer");

var tasks = panel.addWidget("org.kde.plasma.icontasks");
tasks.currentConfigGroup = ["General"];
tasks.writeConfig("iconSpacing", 0);
tasks.writeConfig("launchers", [
    "applications:app.kinolune.desktop",
    "applications:org.mozilla.firefox.desktop",
    "applications:org.kde.dolphin.desktop",
    "applications:org.kde.discover.desktop",
    "applications:org.kde.konsole.desktop",
    "applications:systemsettings.desktop"
].filter(function (name) {
    return applicationExists(name.slice("applications:".length));
}));

panel.addWidget("org.kde.plasma.panelspacer");
panel.addWidget("org.kde.plasma.systemtray");
var clock = panel.addWidget("org.kde.plasma.digitalclock");
clock.currentConfigGroup = ["Appearance"];
clock.writeConfig("autoFontAndSize", false);
clock.writeConfig("fontFamily", "Inter Variable");
clock.writeConfig("fontSize", 10);
clock.writeConfig("fontWeight", 500);
clock.writeConfig("dateFormat", "custom");
clock.writeConfig("customDateFormat", "ddd, d MMM");
panel.addWidget("org.kinolune.tvmode");

var all = desktops();
for (var i = 0; i < all.length; i++) {
    all[i].wallpaperPlugin = "org.kde.image";
    all[i].currentConfigGroup = ["Wallpaper", "org.kde.image", "General"];
    all[i].writeConfig("Image", "file:///usr/share/wallpapers/Kinolune/");
}
