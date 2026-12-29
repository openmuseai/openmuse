Pod::Spec.new do |s|
  s.name = 'openmuse_auth_gotrue'
  s.version = '0.1.0'
  s.summary = 'OpenMuse native authorization adapter.'
  s.description = 'Consent-gated Douyin authorization for the GoTrue authentication plugin.'
  s.homepage = 'https://openmuseai.com'
  # CocoaPods resolves relative license paths from Flutter's plugin symlink.
  s.license = {
    :type => 'AGPL-3.0',
    :text => File.read(File.join(__dir__, '../../../LICENSE'), encoding: 'UTF-8')
  }
  s.author = { 'OpenMuse' => 'https://openmuseai.com' }
  s.source = { :path => '.' }
  s.source_files = 'Classes/**/*'
  s.public_header_files = 'Classes/**/*.h'
  s.static_framework = true
  s.dependency 'Flutter'
  s.dependency 'DouyinOpenSDK', '4.2.6'
  s.dependency 'WechatOpenSDK-XCFramework', '2.1.0'
  s.platform = :ios, '15.1'
  s.pod_target_xcconfig = { 'DEFINES_MODULE' => 'YES' }
end
