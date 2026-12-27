Pod::Spec.new do |s|
  s.name = 'HowlandLook'
  s.version = '1.0.0'
  s.summary = "Finds the person's own photos and pages on the phone, without a connection."
  s.license = { :type => 'Proprietary', :text => 'Copyright Ayers Electronics Inc. All rights reserved.' }
  s.homepage = 'https://howland.ayers.repair'
  s.author = 'Ayers Electronics Inc.'
  s.source = { :path => '.' }
  s.source_files = 'ios/**/*.swift'
  s.resources = ['PrivacyInfo.xcprivacy']
  s.ios.deployment_target = '16.4'
  s.dependency 'Capacitor'
  s.libraries = 'sqlite3', 'z'
  # Newer than the oldest iPhone the app accepts, which must still start without it.
  s.weak_framework = 'FoundationModels'
  s.swift_version = '5.9'
end
