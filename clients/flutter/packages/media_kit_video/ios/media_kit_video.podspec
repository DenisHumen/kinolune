#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html.
# Run `pod lib lint media_kit_video.podspec` to validate before publishing.
#

require_relative '../common/darwin/Podspec/media_kit_utils.rb'

Pod::Spec.new do |s|
  # Setup required files
  system("make -C ../common/darwin HEADERS_DESTDIR=\"$(pwd)/Headers\"")

  # Initialize `MediaKitUtils`
  mku = MediaKitUtils.new(MediaKitUtils::Platform::IOS)

  s.name             = 'media_kit_video'
  s.version          = '0.0.1'
  s.summary          = 'Native implementation for video playback in package:media_kit'
  s.description      = <<-DESC
  Native implementation for video playback in package:media_kit.
                       DESC
  s.homepage         = 'https://github.com/media-kit/media-kit.git'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'Hitesh Kumar Saini' => 'saini123hitesh@gmail.com' }

  s.source           = { :path => '.' }
  s.platform         = :ios, '9.0'
  s.swift_version    = '5.0'
  s.dependency         'Flutter'
  
  # Kinolune (BUG-094): our media_kit_libs_ios_video carries Mpv.framework
  # only after packaging/app/ios/mpv-frameworks.sh. Without it, take the stub
  # (no `-framework Mpv` to fail the link): the app builds and its player
  # says playback is unavailable.
  # Look for it next to this podspec, not under PWD: `pod` keeps the PWD of
  # its parent unless it is a bash wrapper, so PWD may be the app's root and
  # not its ios/. This file sits in .symlinks/plugins/media_kit_video/ios (or
  # packages/media_kit_video/ios): the libs package is two levels up either way.
  mpv_rel = File.join(mku.libs_package, 'ios', 'Frameworks', '.symlinks', 'mpv', 'ios', 'Mpv.framework')
  mpv_candidates = [File.expand_path(File.join('..', '..', mpv_rel), __dir__)]
  # Fallbacks: the app's ios/ as PWD or the working directory (upstream style).
  [ENV['PWD'], Dir.pwd].compact.uniq.each do |dir|
    mpv_candidates << File.join(dir, '.symlinks', 'plugins', mpv_rel)
    mpv_candidates << File.join(dir, 'ios', '.symlinks', 'plugins', mpv_rel)
  end
  mpv_found = mku.libs_found && mpv_candidates.any? { |p| Dir.exist?(p) }
  if mku.libs_found && !mpv_found
    warn("media_kit_video: no Mpv.framework in #{mku.libs_package}: building without video playback")
  end

  if mpv_found
    # Define paths to frameworks dir
    framework_search_paths_iphoneos        = sprintf('$(PROJECT_DIR)/../.symlinks/plugins/%s/ios/Frameworks/.symlinks/mpv/ios', mku.libs_package)
    framework_search_paths_iphonesimulator = sprintf('$(PROJECT_DIR)/../.symlinks/plugins/%s/ios/Frameworks/.symlinks/mpv/ios-simulator', mku.libs_package)

    s.source_files        = 'Classes/plugin/**/*.swift', 'Headers/**/*.h'
    s.pod_target_xcconfig = {
      'DEFINES_MODULE'                               => 'YES',
      'GCC_WARN_INHIBIT_ALL_WARNINGS'                => 'YES',
      'GCC_PREPROCESSOR_DEFINITIONS'                 => '"$(inherited)" GL_SILENCE_DEPRECATION COREVIDEO_SILENCE_GL_DEPRECATION',
      'FRAMEWORK_SEARCH_PATHS[sdk=iphoneos*]'        => sprintf('"$(inherited)" "%s"', framework_search_paths_iphoneos),
      'FRAMEWORK_SEARCH_PATHS[sdk=iphonesimulator*]' => sprintf('"$(inherited)" "%s"', framework_search_paths_iphonesimulator),
      'OTHER_LDFLAGS'                                => '"$(inherited)" -framework Mpv',
      # Flutter.framework does not contain a i386 slice; Kinolune (BUG-094):
      # our Mpv.xcframework has no x86_64 simulator slice (ADR-0183).
      'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386 x86_64',
    }
  else
    s.source_files        = 'Classes/stub/**/*.swift'
    s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
  end
end
