#!/usr/bin/env ruby
# Adds the Home Screen widget (ios/TamaWidget) to ios/Runner.xcodeproj, embedded in the iPhone
# app's PlugIns folder. Idempotent. Run by CI, like tool/add_watch.rb.
require 'xcodeproj'

root = File.expand_path('..', __dir__)
proj_path = File.join(root, 'ios', 'Runner.xcodeproj')
project = Xcodeproj::Project.open(proj_path)
app = project.targets.find { |t| t.name == 'Runner' }
abort 'no Runner target' unless app
if project.targets.any? { |t| t.name == 'TamaWidget' }
  puts 'TamaWidget already in the project'
  exit 0
end

team = ENV['TEAM_ID'] || ''
bundle = (ENV['BUNDLE_ID'] || 'com.lightwave.tama') + '.widget'

w = project.new(Xcodeproj::Project::Object::PBXNativeTarget)
project.targets << w
w.name = 'TamaWidget'
w.product_name = 'TamaWidget'
w.product_type = 'com.apple.product-type.app-extension'
product = project.products_group.new_reference('TamaWidget.appex', :built_products)
product.explicit_file_type = 'wrapper.app-extension'
product.include_in_index = '0'
w.product_reference = product
w.build_configuration_list = project.new(Xcodeproj::Project::Object::XCConfigurationList)
w.build_configuration_list.default_configuration_name = 'Release'
w.build_configuration_list.default_configuration_is_visible = '0'
%w[Debug Release Profile].each do |name|
  c = project.new(Xcodeproj::Project::Object::XCBuildConfiguration)
  c.name = name
  c.build_settings = {
    'SDKROOT' => 'iphoneos',
    'IPHONEOS_DEPLOYMENT_TARGET' => '15.0',
    'TARGETED_DEVICE_FAMILY' => '1,2',
    'PRODUCT_NAME' => '$(TARGET_NAME)',
    'PRODUCT_BUNDLE_IDENTIFIER' => bundle,
    'INFOPLIST_FILE' => 'TamaWidget/Info.plist',
    'GENERATE_INFOPLIST_FILE' => 'NO',
    'CODE_SIGN_STYLE' => 'Automatic',
    'CODE_SIGN_ENTITLEMENTS' => 'TamaWidget/TamaWidget.entitlements',
    'DEVELOPMENT_TEAM' => team,
    'MARKETING_VERSION' => '1.0.0',
    'CURRENT_PROJECT_VERSION' => '1',
    'SWIFT_VERSION' => '5.0',
    'APPLICATION_EXTENSION_API_ONLY' => 'YES',
    'SKIP_INSTALL' => 'YES',
    'LD_RUNPATH_SEARCH_PATHS' => ['$(inherited)', '@executable_path/Frameworks', '@executable_path/../../Frameworks'],
  }
  w.build_configuration_list.build_configurations << c
end

group = project.main_group.new_group('TamaWidget', 'TamaWidget')
w.source_build_phase.add_file_reference(group.new_reference('TamaWidget.swift'))
group.new_reference('Info.plist')
group.new_reference('TamaWidget.entitlements')
w.frameworks_build_phase

# the iPhone app: build the widget first and embed it, before Flutter's "Thin Binary" script
# (after it, Xcode finds a cycle in the build)
app.add_dependency(w)
embed = app.new_copy_files_build_phase('Embed Widget')
embed.dst_subfolder_spec = '13'
embed.dst_path = ''
bf = embed.add_file_reference(product)
bf.settings = { 'ATTRIBUTES' => ['RemoveHeadersOnCopy'] }
app.build_phases.delete(embed)
anchor = app.build_phases.index { |ph| ph.display_name == 'Embed Frameworks' } ||
         app.build_phases.index { |ph| ph.is_a?(Xcodeproj::Project::Object::PBXResourcesBuildPhase) }
app.build_phases.insert(anchor + 1, embed)
puts 'app build phases: ' + app.build_phases.map(&:display_name).join(' | ')

project.save
puts "added TamaWidget (#{bundle}) to #{proj_path}"
