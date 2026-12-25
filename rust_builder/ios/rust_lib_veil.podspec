# Derived from flutter_rust_bridge v2.13.0's MIT-licensed FFI app template.
Pod::Spec.new do |s|
  s.name             = 'rust_lib_veil'
  s.version          = '0.0.1'
  s.summary          = 'Native build integration for the Veil Rust crypto core.'
  s.description      = <<-DESC
Builds and statically links the rust_lib_veil crate through vendored CargoKit.
                       DESC
  s.homepage         = 'https://cjycode.com/flutter_rust_bridge/'
  s.license          = { :file => '../LICENSE' }
  s.author           = 'Veil contributors'

  s.source           = { :path => '.' }
  s.source_files = 'Classes/**/*'
  s.dependency 'Flutter'
  s.platform = :ios, '13.0'

  s.swift_version = '5.0'

  s.script_phase = {
    :name => 'Build Rust library',
    # First argument is relative path to the `rust` folder, second is name of rust library
    :script => 'sh "$PODS_TARGET_SRCROOT/../cargokit/build_pod.sh" ../../rust rust_lib_veil',
    :execution_position => :before_compile,
    :input_files => ['${BUILT_PRODUCTS_DIR}/cargokit_phony'],
    # Let XCode know that the static library referenced in -force_load below is
    # created by this build step.
    :output_files => ["${BUILT_PRODUCTS_DIR}/librust_lib_veil.a"],
  }
  s.pod_target_xcconfig = {
    'DEFINES_MODULE' => 'YES',
    # Flutter.framework does not contain a i386 slice.
    'EXCLUDED_ARCHS[sdk=iphonesimulator*]' => 'i386',
    'OTHER_LDFLAGS' => '-force_load ${BUILT_PRODUCTS_DIR}/librust_lib_veil.a',
  }
end
