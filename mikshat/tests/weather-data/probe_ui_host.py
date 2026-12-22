"""Generate a real UIKit application/XCTest host around probe_ui prepared copies.

This builder never reads or edits the source repository. Call
prepare_host_project(directory, language) after probe_ui.prepare_project has
prepared Sources/MikshatWeatherUIProbe and Tests/MikshatWeatherUIProbeTests.
Invoke xcodebuild with the returned -project path and scheme explicitly.
"""

import argparse
import hashlib
import json
from pathlib import Path
import plistlib
import xml.etree.ElementTree as ET

MODULE = "MikshatWeatherUIProbe"
BUNDLE = "com.mikshat.weather-ui-probe"
PRODUCTION_SOURCES = ("MikshatWeatherData.swift", "MikshatWeatherForecast.swift", "MikshatOfflineWeather.swift",
                      "MikshatWeatherViewController.swift", "MikshatFont.swift", "ApplicationBridges.swift")


def object_id(name):
    return hashlib.sha1(("mikshat-weather-host:" + name).encode()).hexdigest()[:24].upper()


def openstep(value, depth=0):
    indent = "\t" * depth
    child = "\t" * (depth + 1)
    if isinstance(value, dict):
        entries = [child + json.dumps(str(key)) + " = " + openstep(item, depth + 1) + ";"
                   for key, item in value.items()]
        return "{\n" + "\n".join(entries) + "\n" + indent + "}"
    if isinstance(value, (list, tuple)):
        return "(\n" + "\n".join(child + openstep(item, depth + 1) + "," for item in value) + "\n" + indent + ")"
    if isinstance(value, int):
        return str(value)
    return json.dumps(str(value), ensure_ascii=False)


def prepare_host_project(directory, language):
    directory = Path(directory).resolve()
    if language not in ("en", "ar"):
        raise ValueError("The actual weather test language must be en or ar")
    production = directory / "Sources" / MODULE
    tests = directory / "Tests" / (MODULE + "Tests")
    required = [production / name for name in PRODUCTION_SOURCES]
    required += [tests / name for name in ("MikshatWeatherViewTests.swift", "ResponsiveFixtureViewport.swift")]
    required += [production / "Resources" / (locale + ".lproj") / "Localizable.strings" for locale in ("en", "ar")]
    required += [production / "Resources" / "fonts" / (name + ".ttf") for name in (
        "Zain-ExtraLight", "Zain-Light", "Zain-Regular", "00_NotoNaskhArabic-Regular", "Zain-ExtraBold", "Zain-Black")]
    missing = [str(path.relative_to(directory)) for path in required if not path.is_file()]
    if missing:
        raise ValueError("Prepare actual probe sources before creating the host: " + ", ".join(missing))
    bridge = production / "ApplicationBridges.swift"
    content = bridge.read_text()
    if content.count("Bundle.module") == 1:
        bridge.write_text(content.replace("Bundle.module", "Bundle.main"))
    elif "Bundle.module" in content or "Bundle.main.path(forResource:" not in content:
        raise ValueError("Expected actual localization resources from the real app bundle")
    host = directory / "Host"
    host.mkdir(exist_ok=True)
    delegate = '''import UIKit

@main
@MainActor
final class WeatherProbeAppDelegate: UIResponder, UIApplicationDelegate {
  func application(_ application: UIApplication,
                   didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    true
  }

  func application(_ application: UIApplication,
                   configurationForConnecting connectingSceneSession: UISceneSession,
                   options: UIScene.ConnectionOptions) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: "Weather Probe Scene", sessionRole: connectingSceneSession.role)
    configuration.delegateClass = WeatherProbeSceneDelegate.self
    return configuration
  }
}

@MainActor
final class WeatherProbeSceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
    guard let scene = scene as? UIWindowScene else { return }
    let window = UIWindow(windowScene: scene)
    let controller = UIViewController()
    controller.view.backgroundColor = .systemBackground
    window.rootViewController = controller
    self.window = window
    window.makeKeyAndVisible()
  }
}
'''
    (host / "AppDelegate.swift").write_text(delegate)
    info = {
        "CFBundleDevelopmentRegion": "en",
        "CFBundleLocalizations": ["en", "ar"],
        "CFBundleDisplayName": "Weather UI Probe",
        "CFBundleExecutable": "$(EXECUTABLE_NAME)",
        "CFBundleIdentifier": "$(PRODUCT_BUNDLE_IDENTIFIER)",
        "CFBundleInfoDictionaryVersion": "6.0",
        "CFBundleName": "$(PRODUCT_NAME)",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": "1.0",
        "CFBundleVersion": "1",
        "LSRequiresIPhoneOS": True,
        "UILaunchScreen": {},
        "UISupportedInterfaceOrientations": ["UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft",
                                             "UIInterfaceOrientationLandscapeRight", "UIInterfaceOrientationPortraitUpsideDown"],
        "UISupportedInterfaceOrientations~ipad": ["UIInterfaceOrientationPortrait", "UIInterfaceOrientationLandscapeLeft",
                                                  "UIInterfaceOrientationLandscapeRight", "UIInterfaceOrientationPortraitUpsideDown"],
        "UIApplicationSceneManifest": {
            "UIApplicationSupportsMultipleScenes": False,
            "UISceneConfigurations": {
                "UIWindowSceneSessionRoleApplication": [{
                    "UISceneConfigurationName": "Weather Probe Scene",
                    "UISceneDelegateClassName": "$(PRODUCT_MODULE_NAME).WeatherProbeSceneDelegate",
                }],
            },
        },
    }
    (host / "Info.plist").write_bytes(plistlib.dumps(info))
    objects = {}

    def add(identifier, isa, **fields):
        key = object_id(identifier)
        if key in objects:
            raise ValueError("Duplicate project object " + identifier)
        objects[key] = {"isa": isa, **fields}
        return key

    source_names = PRODUCTION_SOURCES
    app_refs = [add("source:" + name, "PBXFileReference", lastKnownFileType="sourcecode.swift", path=name,
                    sourceTree="<group>") for name in source_names]
    app_group = add("group:app", "PBXGroup", children=app_refs, name="Production weather sources",
                    path="Sources/" + MODULE, sourceTree="<group>")
    test_names = ("MikshatWeatherViewTests.swift", "ResponsiveFixtureViewport.swift")
    test_refs = [add("test:" + name, "PBXFileReference", lastKnownFileType="sourcecode.swift", path=name,
                     sourceTree="<group>") for name in test_names]
    test_group = add("group:tests", "PBXGroup", children=test_refs, name="Actual weather UIKit tests",
                     path="Tests/" + MODULE + "Tests", sourceTree="<group>")
    delegate_ref = add("source:delegate", "PBXFileReference", lastKnownFileType="sourcecode.swift", path="AppDelegate.swift",
                       sourceTree="<group>")
    info_ref = add("source:info", "PBXFileReference", lastKnownFileType="text.plist.xml", path="Info.plist", sourceTree="<group>")
    host_group = add("group:host", "PBXGroup", children=[delegate_ref, info_ref], name="Real UIKit host", path="Host",
                     sourceTree="<group>")
    strings_refs = [add("strings:" + locale, "PBXFileReference", lastKnownFileType="text.plist.strings", name=locale,
                        path=locale + ".lproj/Localizable.strings", sourceTree="<group>") for locale in ("en", "ar")]
    strings_group = add("strings:variant", "PBXVariantGroup", children=strings_refs, name="Localizable.strings",
                        sourceTree="<group>")
    fonts_ref = add("fonts:folder", "PBXFileReference", lastKnownFileType="folder", path="fonts", sourceTree="<group>")
    resource_group = add("group:resources", "PBXGroup", children=[strings_group, fonts_ref], name="Actual localization resources",
                         path="Sources/" + MODULE + "/Resources", sourceTree="<group>")
    framework_refs = [add("framework:" + name, "PBXFileReference", lastKnownFileType="wrapper.framework", name=name,
                          path="System/Library/Frameworks/" + name, sourceTree="SDKROOT")
                      for name in ("UIKit.framework", "Foundation.framework", "Network.framework", "CoreText.framework")]
    framework_group = add("group:frameworks", "PBXGroup", children=framework_refs, name="Apple SDK frameworks", sourceTree="<group>")
    app_product = add("product:app", "PBXFileReference", explicitFileType="wrapper.application", includeInIndex=0,
                      path=MODULE + ".app", sourceTree="BUILT_PRODUCTS_DIR")
    test_product = add("product:tests", "PBXFileReference", explicitFileType="wrapper.cfbundle", includeInIndex=0,
                       path=MODULE + "Tests.xctest", sourceTree="BUILT_PRODUCTS_DIR")
    products_group = add("group:products", "PBXGroup", children=[app_product, test_product], name="Products", sourceTree="<group>")
    main_group = add("group:main", "PBXGroup", children=[app_group, host_group, test_group, resource_group,
                                                        framework_group, products_group], sourceTree="<group>")

    def build_files(label, refs):
        return [add("build:" + label + ":" + reference, "PBXBuildFile", fileRef=reference) for reference in refs]

    app_sources = add("phase:app:sources", "PBXSourcesBuildPhase", buildActionMask=2147483647,
                      files=build_files("app:sources", app_refs + [delegate_ref]), runOnlyForDeploymentPostprocessing=0)
    app_resources = add("phase:app:resources", "PBXResourcesBuildPhase", buildActionMask=2147483647,
                        files=build_files("app:resources", [strings_group, fonts_ref]), runOnlyForDeploymentPostprocessing=0)
    app_frameworks = add("phase:app:frameworks", "PBXFrameworksBuildPhase", buildActionMask=2147483647,
                         files=build_files("app:frameworks", framework_refs), runOnlyForDeploymentPostprocessing=0)
    test_sources = add("phase:tests:sources", "PBXSourcesBuildPhase", buildActionMask=2147483647,
                       files=build_files("tests:sources", test_refs), runOnlyForDeploymentPostprocessing=0)
    test_resources = add("phase:tests:resources", "PBXResourcesBuildPhase", buildActionMask=2147483647,
                         files=[], runOnlyForDeploymentPostprocessing=0)
    test_frameworks = add("phase:tests:frameworks", "PBXFrameworksBuildPhase", buildActionMask=2147483647,
                          files=[], runOnlyForDeploymentPostprocessing=0)
    app_target_id, test_target_id, project_id = (object_id(name) for name in ("target:app", "target:tests", "project"))
    proxy = add("dependency:proxy", "PBXContainerItemProxy", containerPortal=project_id, proxyType=1,
                remoteGlobalIDString=app_target_id, remoteInfo=MODULE)
    dependency = add("dependency:app", "PBXTargetDependency", target=app_target_id, targetProxy=proxy)

    common = {
        "CLANG_ENABLE_MODULES": "YES", "CODE_SIGNING_ALLOWED": "NO", "CODE_SIGNING_REQUIRED": "NO",
        "IPHONEOS_DEPLOYMENT_TARGET": "15.0", "SDKROOT": "iphonesimulator", "SUPPORTED_PLATFORMS": "iphonesimulator",
        "SWIFT_VERSION": "5.0", "TARGETED_DEVICE_FAMILY": "1,2", "ONLY_ACTIVE_ARCH": "YES",
        "CLANG_ENABLE_OBJC_ARC": "YES", "ENABLE_USER_SCRIPT_SANDBOXING": "YES",
    }

    def configurations(label, base):
        configs = []
        for configuration in ("Debug", "Release"):
            settings = dict(base)
            settings["SWIFT_OPTIMIZATION_LEVEL"] = "-Onone" if configuration == "Debug" else "-O"
            settings["SWIFT_ACTIVE_COMPILATION_CONDITIONS"] = "DEBUG" if configuration == "Debug" else ""
            configs.append(add("configuration:" + label + ":" + configuration, "XCBuildConfiguration",
                               buildSettings=settings, name=configuration))
        return add("configurations:" + label, "XCConfigurationList", buildConfigurations=configs,
                   defaultConfigurationIsVisible=0, defaultConfigurationName="Debug")

    app_settings = {
        "PRODUCT_NAME": "$(TARGET_NAME)", "PRODUCT_MODULE_NAME": MODULE, "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE,
        "INFOPLIST_FILE": "Host/Info.plist", "GENERATE_INFOPLIST_FILE": "NO", "ENABLE_TESTABILITY": "YES",
        "DEAD_CODE_STRIPPING": "NO", "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks"],
    }
    test_settings = {
        "PRODUCT_NAME": "$(TARGET_NAME)", "PRODUCT_BUNDLE_IDENTIFIER": BUNDLE + ".tests",
        "GENERATE_INFOPLIST_FILE": "YES", "TEST_TARGET_NAME": MODULE,
        "TEST_HOST": "$(BUILT_PRODUCTS_DIR)/" + MODULE + ".app/" + MODULE,
        "BUNDLE_LOADER": "$(TEST_HOST)", "ENABLE_TESTABILITY": "YES", "ENABLE_TESTING_SEARCH_PATHS": "YES",
        "LD_RUNPATH_SEARCH_PATHS": ["$(inherited)", "@executable_path/Frameworks", "@loader_path/Frameworks"],
    }
    app_config = configurations("app", app_settings)
    test_config = configurations("tests", test_settings)
    project_config = configurations("project", common)
    add("target:app", "PBXNativeTarget", buildConfigurationList=app_config,
        buildPhases=[app_sources, app_frameworks, app_resources], buildRules=[], dependencies=[], name=MODULE,
        productName=MODULE, productReference=app_product, productType="com.apple.product-type.application")
    add("target:tests", "PBXNativeTarget", buildConfigurationList=test_config,
        buildPhases=[test_sources, test_frameworks, test_resources], buildRules=[], dependencies=[dependency],
        name=MODULE + "Tests", productName=MODULE + "Tests", productReference=test_product,
        productType="com.apple.product-type.bundle.unit-test")
    add("project", "PBXProject", attributes={"BuildIndependentTargetsInParallel": "YES", "LastUpgradeCheck": "2700",
        "TargetAttributes": {app_target_id: {"CreatedOnToolsVersion": "27.0"},
                             test_target_id: {"CreatedOnToolsVersion": "27.0", "TestTargetID": app_target_id}}},
        buildConfigurationList=project_config, compatibilityVersion="Xcode 14.0", developmentRegion="en",
        hasScannedForEncodings=0, knownRegions=["en", "ar", "Base"], mainGroup=main_group,
        productRefGroup=products_group, projectDirPath="", projectRoot="", targets=[app_target_id, test_target_id])
    project = directory / (MODULE + ".xcodeproj")
    project.mkdir(exist_ok=True)
    document = {"archiveVersion": 1, "classes": {}, "objectVersion": 56, "objects": objects, "rootObject": project_id}
    (project / "project.pbxproj").write_text("// !$*UTF8*$!\n" + openstep(document) + "\n")

    def buildable(parent, target_id, product, target):
        return ET.SubElement(parent, "BuildableReference", {
            "BuildableIdentifier": "primary", "BlueprintIdentifier": target_id,
            "BuildableName": product, "BlueprintName": target,
            "ReferencedContainer": "container:" + project.name,
        })

    scheme = ET.Element("Scheme", {"LastUpgradeVersion": "2700", "version": "1.3"})
    build = ET.SubElement(scheme, "BuildAction", {"parallelizeBuildables": "YES", "buildImplicitDependencies": "YES"})
    entries = ET.SubElement(build, "BuildActionEntries")
    for target, target_id, product in ((MODULE, app_target_id, MODULE + ".app"),
                                       (MODULE + "Tests", test_target_id, MODULE + "Tests.xctest")):
        is_app = target == MODULE
        entry = ET.SubElement(entries, "BuildActionEntry", {"buildForTesting": "YES",
            "buildForRunning": "YES" if is_app else "NO", "buildForProfiling": "YES" if is_app else "NO",
            "buildForArchiving": "YES" if is_app else "NO", "buildForAnalyzing": "YES"})
        buildable(entry, target_id, product, target)
    test_action = ET.SubElement(scheme, "TestAction", {"buildConfiguration": "Debug",
        "selectedDebuggerIdentifier": "Xcode.DebuggerFoundation.Debugger.LLDB",
        "selectedLauncherIdentifier": "Xcode.IDEFoundation.Launcher.LLDB", "shouldUseLaunchSchemeArgsEnv": "YES"})
    testables = ET.SubElement(test_action, "Testables")
    testable = ET.SubElement(testables, "TestableReference", {"skipped": "NO", "parallelizable": "NO"})
    buildable(testable, test_target_id, MODULE + "Tests.xctest", MODULE + "Tests")
    expansion = ET.SubElement(test_action, "MacroExpansion")
    buildable(expansion, app_target_id, MODULE + ".app", MODULE)
    launch = ET.SubElement(scheme, "LaunchAction", {"buildConfiguration": "Debug",
        "selectedDebuggerIdentifier": "Xcode.DebuggerFoundation.Debugger.LLDB",
        "selectedLauncherIdentifier": "Xcode.IDEFoundation.Launcher.LLDB", "launchStyle": "0",
        "useCustomWorkingDirectory": "NO", "ignoresPersistentStateOnLaunch": "NO",
        "debugDocumentVersioning": "YES", "debugServiceExtension": "internal", "allowLocationSimulation": "YES"})
    runnable = ET.SubElement(launch, "BuildableProductRunnable", {"runnableDebuggingMode": "0"})
    buildable(runnable, app_target_id, MODULE + ".app", MODULE)
    profile = ET.SubElement(scheme, "ProfileAction", {"buildConfiguration": "Release", "shouldUseLaunchSchemeArgsEnv": "YES",
        "savedToolIdentifier": "", "useCustomWorkingDirectory": "NO", "debugDocumentVersioning": "YES"})
    buildable(ET.SubElement(profile, "BuildableProductRunnable", {"runnableDebuggingMode": "0"}),
              app_target_id, MODULE + ".app", MODULE)
    ET.SubElement(scheme, "AnalyzeAction", {"buildConfiguration": "Debug"})
    ET.SubElement(scheme, "ArchiveAction", {"buildConfiguration": "Release", "revealArchiveInOrganizer": "YES"})
    scheme_path = project / "xcshareddata/xcschemes" / (MODULE + ".xcscheme")
    scheme_path.parent.mkdir(parents=True, exist_ok=True)
    ET.indent(scheme)
    scheme_path.write_bytes(ET.tostring(scheme, encoding="utf-8", xml_declaration=True))
    return {"project": str(project), "scheme": MODULE, "appBundleIdentifier": BUNDLE,
            "testBundleIdentifier": BUNDLE + ".tests", "host": "Real UIApplication and UIWindowScene; blank root controller",
            "localization": "Actual en/ar Localizable.strings in Bundle.main", "language": language,
            "objects": len(objects), "schemePath": str(scheme_path),
            "generatedSHA256": {str(path.relative_to(directory)): hashlib.sha256(path.read_bytes()).hexdigest()
                                for path in (host / "AppDelegate.swift", host / "Info.plist", bridge,
                                             project / "project.pbxproj", scheme_path)}}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--language", choices=("en", "ar"), default="en")
    args = parser.parse_args()
    print(json.dumps(prepare_host_project(args.directory, args.language), indent=2))


if __name__ == "__main__":
    main()
