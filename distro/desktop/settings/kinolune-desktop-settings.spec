# SPDX-License-Identifier: MPL-2.0
# Plasma packages of Fedora require its settings and look-and-feel packages,
# which bring the Fedora theme, wallpaper and logo. This package without files
# answers for them (DIST-042); our own defaults are in distro/desktop/rootfs
# and distro/desktop/theme. Built in distro/Containerfile, never published.
# plasma_evr: version-release of plasma-workspace in the repository.
%{!?plasma_evr: %global plasma_evr 0}

Name:           kinolune-desktop-settings
Version:        1
Release:        1
Summary:        Stands in for the Fedora branded settings of Plasma
License:        MPL-2.0
URL:            https://github.com/DenisHumen/kinolune
BuildArch:      noarch
Provides:       kde-settings = 1000
Provides:       kde-settings-plasma = 1000
Provides:       plasma-lookandfeel-fedora = %{plasma_evr}

%description
Kinolune OS Desktop ships its own neutral defaults of Plasma. This package has
no files; it satisfies the dependencies of Plasma on the Fedora branded ones.

%files
