require 'xcodeproj'
require 'fileutils'
project = Xcodeproj::Project.open('AltStore.xcodeproj')
app = project.targets.find { |t| t.name == 'SideStore' } || abort('SideStore target absent')
kind = Xcodeproj::Constants::PRODUCT_TYPE_UTI.key('com.apple.product-type.bundle.ui-testing') || abort('xcodeproj UI-testing type absent')
test = project.new_target(kind, 'DisposableFavoritesSmoke', :ios, '17.0')
source = File.expand_path('scripts/tests/favorites-simulator/FavoritesSmoke.swift')
ref = project.main_group.new_file(source)
test.source_build_phase.add_file_reference(ref)
test.add_dependency(app)
test.build_configurations.each do |c|
  c.build_settings.merge!({
    'PRODUCT_BUNDLE_IDENTIFIER' => 'com.SideStore.DisposableFavoritesSmoke',
    'PRODUCT_NAME' => 'DisposableFavoritesSmoke',
    'PRODUCT_MODULE_NAME' => 'DisposableFavoritesSmoke',
    'INFOPLIST_FILE' => '',
    'CODE_SIGN_ENTITLEMENTS' => '',
    'GENERATE_INFOPLIST_FILE' => 'YES',
    'SWIFT_VERSION' => '5.0',
    'TARGETED_DEVICE_FAMILY' => '1',
    'SUPPORTED_PLATFORMS' => 'iphonesimulator',
    'SDKROOT' => 'iphonesimulator',
    'TEST_TARGET_NAME' => app.name,
    'IPHONEOS_DEPLOYMENT_TARGET' => '17.0'
  })
end
attrs = project.root_object.attributes['TargetAttributes'] ||= {}
attrs[test.uuid] = {'TestTargetID' => app.uuid, 'CreatedOnToolsVersion' => '27.2'}
project.save
def reference(target)
  %Q[<BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="#{target.uuid}" BuildableName="#{target.product_reference.path}" BlueprintName="#{target.name}" ReferencedContainer="container:AltStore.xcodeproj"/>]
end
scheme = <<~XML
  <?xml version="1.0" encoding="UTF-8"?>
  <Scheme LastUpgradeVersion="2720" version="1.7">
    <BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES">
      <BuildActionEntries>
        <BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">#{reference(app)}</BuildActionEntry>
        <BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="NO">#{reference(test)}</BuildActionEntry>
      </BuildActionEntries>
    </BuildAction>
    <TestAction buildConfiguration="Release" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES">
      <Testables><TestableReference skipped="NO">#{reference(test)}</TestableReference></Testables>
    </TestAction>
  </Scheme>
XML
folder = 'AltStore.xcodeproj/xcshareddata/xcschemes'
FileUtils.mkdir_p(folder)
File.write(folder + '/DisposableFavoritesSmoke.xcscheme', scheme)
puts "Added disposable UI-only test target #{test.uuid}"
