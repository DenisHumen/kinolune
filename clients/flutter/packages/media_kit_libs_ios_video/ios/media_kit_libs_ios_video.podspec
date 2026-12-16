# SPDX-License-Identifier: MPL-2.0
#
# Embeds the xcframeworks that packaging/app/ios/mpv-frameworks.sh put into
# ios/Frameworks (BUG-094): Mpv (our LGPL-2.1 libmpv) and the LGPL-2.1 FFmpeg
# frameworks it links, and smb2 (our LGPL-2.1 libsmb2, smb-framework.sh,
# BUG-156), which the core opens at run time. media_kit_video links `-framework Mpv` from
# Frameworks/.symlinks/mpv/ios(-simulator), which the script creates too.
# Without them the app still builds: our media_kit_video podspec then takes
# its stub and the player says playback is unavailable (pa_player).
frameworks = Dir[File.join(__dir__, 'Frameworks', '*.xcframework')].map { |f| File.join('Frameworks', File.basename(f)) }
if frameworks.empty?
  warn('media_kit_libs_ios_video: no Mpv.xcframework in ios/Frameworks: the app builds without a player. ' \
       'Run packaging/app/ios/mpv-frameworks.sh clients/flutter/packages/media_kit_libs_ios_video/ios/Frameworks ' \
       '<libmpv-ios-arm64> <libmpv-ios-sim-arm64> first (packaging/app/ios/README.md).')
end

Pod::Spec.new do |s|
  s.name             = 'media_kit_libs_ios_video'
  s.version          = '1.1.4'
  s.summary          = 'LGPL libmpv and FFmpeg frameworks for package:media_kit on iOS (Kinolune)'
  s.homepage         = 'https://github.com/DenisHumen/kinolune'
  s.license          = { :type => 'MPL-2.0' }
  s.author           = 'Kinolune contributors'
  s.source           = { :path => '.' }
  s.source_files     = 'Classes/**/*'
  s.dependency 'Flutter'
  s.vendored_frameworks = frameworks unless frameworks.empty?
  s.platform = :ios, '15.0'
  # Simulator slices are arm64 only (ADR-0183).
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES', 'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386 x86_64' }
  s.swift_version = '5.0'
end
