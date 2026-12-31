# SPDX-License-Identifier: MPL-2.0
# The App Store variant of pa_store_billing (SUB-049) for CocoaPods builds;
# Swift Package Manager builds use pa_store_billing/Package.swift with the
# same sources.
Pod::Spec.new do |s|
  s.name             = 'pa_store_billing'
  s.version          = '0.1.0'
  s.summary          = 'Kinolune+ in the App Store: the sheet of Apple for managing it.'
  s.homepage         = 'https://github.com/DenisHumen/kinolune'
  s.license          = { :type => 'MPL-2.0' }
  s.author           = 'Kinolune contributors'
  s.source           = { :path => '.' }
  s.source_files     = 'pa_store_billing/Sources/pa_store_billing/**/*.swift'
  s.dependency 'Flutter'
  s.platform         = :ios, '15.0'
  s.frameworks       = 'StoreKit', 'UIKit'
  s.swift_version    = '5.0'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
