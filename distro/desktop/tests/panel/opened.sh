#!/bin/bash
# a stand-in for the app that writes down its links
mkdir -p ~/.local/share/applications
printf '#!/bin/sh\necho "$(date +%%s.%%N) $@" >> /out/opened.log\n' > ~/opened; chmod +x ~/opened
sed "s|^Exec=.*|Exec=$HOME/opened %U|" /usr/share/applications/app.kinolune.desktop > ~/.local/share/applications/app.kinolune.desktop
for i in org.kde.kcalc systemsettings; do sed "s|^Exec=.*|Exec=$HOME/opened $i|; /^DBusActivatable/d" /usr/share/applications/$i.desktop > ~/.local/share/applications/$i.desktop; done
kbuildsycoca6 >/dev/null 2>&1; xdg-mime query default x-scheme-handler/kinolune
