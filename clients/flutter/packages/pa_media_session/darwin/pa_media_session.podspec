# SPDX-License-Identifier: MPL-2.0
# pa_media_session (PLAY-DSK-006) for CocoaPods builds; Swift Package Manager
# builds use pa_media_session/Package.swift with the same sources.
Pod::Spec.new do |s|
  s.name                  = 'pa_media_session'
  s.version               = '0.1.0'
  s.summary               = 'Kinolune in Now Playing: the lock screen, Control Center, media keys.'
  s.homepage              = 'https://github.com/DenisHumen/kinolune'
  s.license               = { :type => 'MPL-2.0' }
  s.author                = 'Kinolune contributors'
  s.source                = { :path => '.' }
  s.source_files          = 'pa_media_session/Sources/pa_media_session/**/*.swift'
  s.ios.dependency 'Flutter'
  s.osx.dependency 'FlutterMacOS'
  s.ios.deployment_target = '13.0'
  s.osx.deployment_target = '11.0'
  s.frameworks            = 'AVFoundation', 'MediaPlayer'
  s.swift_version         = '5.0'
  s.pod_target_xcconfig   = { 'DEFINES_MODULE' => 'YES' }
end
