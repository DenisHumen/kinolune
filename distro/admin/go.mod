module github.com/DenisHumen/kinolune/distro/admin

go 1.24

require (
	github.com/godbus/dbus/v5 v5.2.4
	github.com/msteinert/pam/v2 v2.1.0
)

require (
	github.com/DenisHumen/kinolune/distro/i18n v0.0.0
	golang.org/x/sys v0.27.0 // indirect
)

replace github.com/DenisHumen/kinolune/distro/i18n => ../i18n
