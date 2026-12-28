#
# To learn more about a Podspec see http://guides.cocoapods.org/syntax/podspec.html
#
Pod::Spec.new do |s|
  s.name             = 'maplibre_gl'
  s.version          = '0.27.0'
  s.summary          = 'MapLibre GL Flutter plugin'
  s.description      = <<-DESC
MapLibre GL Flutter plugin.
                       DESC
  s.homepage         = 'https://maplibre.org'
  s.license          = { :file => '../LICENSE' }
  s.author           = { 'MapLibre' => 'info@maplibre.org' }
  s.source           = { :path => '.' }
  s.source_files = 'maplibre_gl/Sources/maplibre_gl/**/*', 'maplibre_gl/Sources/maplibre_gl_objc/**/*'
  s.public_header_files = 'maplibre_gl/Sources/maplibre_gl_objc/include/*.h'
  s.dependency 'Flutter'
  # 7.0.0 is the last version on CocoaPods. Package.swift has the current one, so the Swift
  # code must build with both. scripts/lib/generate.dart reads this older version.
  s.dependency 'MapLibre', '7.0.0'
  s.swift_version = '5.0'
  s.ios.deployment_target = '15.5'
end

