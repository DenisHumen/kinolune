# SPDX-License-Identifier: MPL-2.0
# pa_haptics (UI-062) for CocoaPods builds; Swift Package Manager builds use
# pa_haptics/Package.swift with the same sources.
Pod::Spec.new do |s|
  s.name             = 'pa_haptics'
  s.version          = '0.1.0'
  s.summary          = 'Kinolune haptic feedback: Core Haptics and UIFeedbackGenerator.'
  s.homepage         = 'https://github.com/DenisHumen/kinolune'
  s.license          = { :type => 'MPL-2.0' }
  s.author           = 'Kinolune contributors'
  s.source           = { :path => '.' }
  s.source_files     = 'pa_haptics/Sources/pa_haptics/**/*.swift'
  s.dependency 'Flutter'
  s.platform         = :ios, '13.0'
  s.frameworks       = 'AVFoundation', 'CoreHaptics', 'CoreMotion', 'QuartzCore', 'UIKit'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
