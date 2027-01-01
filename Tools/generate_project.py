#!/usr/bin/env python3
"""Regenerate the apps and the Live Activity extension. No third-party tools required.

Run only after editing this manifest. Replaces project.pbxproj and both shared schemes.
"""
import json
from pathlib import Path
import re
from xml.etree import ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
OUT = ROOT / "AEQ.xcodeproj"
SCHEMES = OUT / "xcshareddata/xcschemes"
SCHEMES.mkdir(parents=True, exist_ok=True)

MAC, WIDGET, IOS, ISLAND = "AEQ", "AEQWidget", "AEQPocket", "AEQLive"
SOURCES = {
    WIDGET: [
        "Core/Headphone.swift",
        "Mac/Widget/WidgetShared.swift",
        "Mac/Widget/AEQWidgetIntents.swift",
        "Mac/Widget/AEQWidgetViews.swift",
        "Mac/Widget/AEQWidgetBundle.swift",
    ],
    MAC: [
        "Core/AACBlock.swift", "Core/StreamAudio.swift", "Core/Headphone.swift", "Core/LibrarySong.swift",
        "Core/FileTransport.swift", "Core/LibraryClient.swift", "Core/OwnedLibrary.swift",
        "iOS/PlaybackState.swift", "Mac/StreamPanel.swift", "Mac/Broadcast.swift", "Mac/MusicFolder.swift", "Mac/AudioModel.swift",
        "Mac/TransportBar.swift", "Mac/Playback.swift", "Mac/RangeDecoder.swift", "Mac/Profiles.swift", "Mac/Control.swift", "Mac/AudioRoute.swift", "Mac/AEQApp.swift",
        "Mac/Studio.swift", "Mac/Verification.swift", "Mac/WidgetBridge.swift",
        "Mac/Widget/WidgetShared.swift", "Mac/Widget/AEQWidgetIntents.swift", "Mac/Widget/AEQWidgetViews.swift",
        "Mac/Capture/PlinkCapture.m", "Core/PlinkDSP.c",
    ],
    ISLAND: [
        "Core/Headphone.swift", "iOS/Island/RecordArt.swift", "iOS/Island/ListeningActivity.swift",
        "iOS/Island/ListeningWidget.swift",
    ],
    IOS: [
        "iOS/Island/RecordArt.swift", "iOS/Island/ListeningActivity.swift", "iOS/ActivityController.swift",
        "Core/AACBlock.swift", "Core/StreamAudio.swift", "Core/Headphone.swift", "Core/LibrarySong.swift",
        "Core/FileTransport.swift", "Core/LibraryClient.swift", "Core/OwnedLibrary.swift",
        "iOS/Pair.swift", "iOS/PairCamera.swift", "iOS/StreamPacket.swift", "iOS/Mobile.swift",
        "iOS/Receiver.swift", "iOS/Player.swift", "iOS/PlaybackState.swift", "iOS/PhoneRoute.swift", "iOS/AEQApp.swift",
        "Core/PlinkDSP.c",
    ],
}
for app in (MAC, IOS):
    SOURCES[app] += ["Shared/BlindABEngine.swift", "Shared/BlindPreview.swift", "Shared/BlindABView.swift", "Shared/BlindSources.swift"]
EXTRAS = [
    "Server/library.py",
    "Shared/BlindMix.h",
    "Mac/Assets.xcassets", "Core/Brand.xcassets", "iOS/Assets.xcassets", "iOS/PrivacyInfo.xcprivacy",
    "iOS/Island/Info.plist", "Mac/Capture/StreamRing.h", "Mac/Capture/StreamRing.inc", "iOS/Info.plist",
    "Core/PlinkDSP.h", "Mac/Bridge.h", "Mac/Info.plist",
    "Mac/AEQ.entitlements.plist", "Mac/Widget/Info.plist", "Mac/Widget/AEQWidget.entitlements.plist",
    "Mac/Capture/PlinkCapture.h", "Mac/Capture/StereoBuffers.h",
]
LINK = {MAC: ["AppIntents", "AppKit", "CoreAudio", "Foundation", "SwiftUI", "WidgetKit"],
        WIDGET: ["AppIntents", "AppKit", "Foundation", "SwiftUI", "WidgetKit"],
        ISLAND: ["ActivityKit", "WidgetKit", "SwiftUI"],
        IOS: ["ActivityKit", "AVFoundation", "Foundation", "SwiftUI", "UniformTypeIdentifiers"]}
FILE_TYPES = {".py": "text.script.python", ".xcprivacy": "text.xml", ".xcassets": "folder.assetcatalog", ".inc": "sourcecode.c.h", ".swift": "sourcecode.swift", ".c": "sourcecode.c.c", ".m": "sourcecode.c.objc",
              ".h": "sourcecode.c.h", ".plist": "text.plist.xml"}
PROJECT = dict(
    ALWAYS_SEARCH_USER_PATHS="NO", CLANG_ENABLE_MODULES="YES", CLANG_ENABLE_OBJC_ARC="YES",
    CLANG_ENABLE_OBJC_WEAK="YES", GCC_C_LANGUAGE_STANDARD="gnu11", GCC_NO_COMMON_BLOCKS="YES",
    SWIFT_VERSION="5.0", MARKETING_VERSION="0.1.0", CURRENT_PROJECT_VERSION="1",
    PRODUCT_NAME="$(TARGET_NAME)", AEQ_MOBILE_BUNDLE_ID="local.aeq.pocket",
)
SETTINGS = {
    WIDGET: dict(
        SDKROOT="macosx", SUPPORTED_PLATFORMS="macosx", MACOSX_DEPLOYMENT_TARGET="14.4",
        PRODUCT_BUNDLE_IDENTIFIER="local.aeq.audio.widget",
        CODE_SIGN_IDENTITY="-", CODE_SIGN_STYLE="Manual",
        ENABLE_APP_SANDBOX="YES", ENABLE_HARDENED_RUNTIME="YES",
        CODE_SIGN_ENTITLEMENTS="Mac/Widget/AEQWidget.entitlements.plist",
        INFOPLIST_FILE="Mac/Widget/Info.plist", GENERATE_INFOPLIST_FILE="NO",
        APPLICATION_EXTENSION_API_ONLY="YES", SKIP_INSTALL="YES",
        LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/../Frameworks",
                                 "@executable_path/../../../../Frameworks"],
    ),
    MAC: dict(
        ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon", SDKROOT="macosx", SUPPORTED_PLATFORMS="macosx", MACOSX_DEPLOYMENT_TARGET="14.4",
        PRODUCT_BUNDLE_IDENTIFIER="local.aeq.audio",
        CODE_SIGN_IDENTITY="-", CODE_SIGN_STYLE="Manual",
        ENABLE_APP_SANDBOX="NO", ENABLE_HARDENED_RUNTIME="YES",
        CODE_SIGN_ENTITLEMENTS="Mac/AEQ.entitlements.plist",
        INFOPLIST_FILE="Mac/Info.plist", GENERATE_INFOPLIST_FILE="NO",
        SWIFT_OBJC_BRIDGING_HEADER="Mac/Bridge.h",
        HEADER_SEARCH_PATHS=["$(inherited)", "$(SRCROOT)/Core", "$(SRCROOT)/Mac/Capture"],
        LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/../Frameworks"],
    ),
    ISLAND: dict(
        CURRENT_PROJECT_VERSION="15", SDKROOT="iphoneos", SUPPORTED_PLATFORMS="iphoneos iphonesimulator",
        IPHONEOS_DEPLOYMENT_TARGET="17.0", TARGETED_DEVICE_FAMILY="1",
        PRODUCT_BUNDLE_IDENTIFIER="$(AEQ_MOBILE_BUNDLE_ID).live", SUPPORTS_MACCATALYST="NO",
        CODE_SIGN_STYLE="Automatic", GENERATE_INFOPLIST_FILE="YES",
        INFOPLIST_FILE="iOS/Island/Info.plist", APPLICATION_EXTENSION_API_ONLY="YES",
        SKIP_INSTALL="YES", LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks",
                                                     "@executable_path/../../Frameworks"],
    ),
    IOS: dict(
        CURRENT_PROJECT_VERSION="15", SDKROOT="iphoneos", SUPPORTED_PLATFORMS="iphoneos iphonesimulator",
        IPHONEOS_DEPLOYMENT_TARGET="17.0", TARGETED_DEVICE_FAMILY="1",
        PRODUCT_BUNDLE_IDENTIFIER="$(AEQ_MOBILE_BUNDLE_ID)", SUPPORTS_MACCATALYST="NO",
        CODE_SIGN_STYLE="Automatic", GENERATE_INFOPLIST_FILE="YES",
        ASSETCATALOG_COMPILER_APPICON_NAME="AppIcon",
        INFOPLIST_FILE="iOS/Info.plist", INFOPLIST_KEY_CFBundleDisplayName="AEQ Mobile",
        INFOPLIST_KEY_UIApplicationSceneManifest_Generation="YES",
        INFOPLIST_KEY_UISupportedInterfaceOrientations="UIInterfaceOrientationPortrait",
        SWIFT_OBJC_BRIDGING_HEADER="Shared/BlindMix.h",
        HEADER_SEARCH_PATHS=["$(inherited)", "$(SRCROOT)/Core"],
        LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/Frameworks"],
    ),
}

MAC_TEAM = SETTINGS[IOS].get("DEVELOPMENT_TEAM", "")
MAC_APP_GROUP = f"{MAC_TEAM}.local.aeq.audio.shared" if MAC_TEAM else "local.aeq.audio.shared"
for mac_target in (MAC, WIDGET):
    SETTINGS[mac_target]["AEQ_APP_GROUP"] = MAC_APP_GROUP

objects = {}


def add(isa, **fields):
    key = f"A{len(objects) + 1:023X}"
    objects[key] = dict(isa=isa, **fields)
    return key


def configurations(base, project=False):
    items = []
    for mode in ("Debug", "Release"):
        settings = base.copy()
        if project and mode == "Debug":
            settings.update(DEBUG_INFORMATION_FORMAT="dwarf", GCC_OPTIMIZATION_LEVEL="0",
                            SWIFT_OPTIMIZATION_LEVEL="-Onone", SWIFT_ACTIVE_COMPILATION_CONDITIONS="DEBUG",
                            ONLY_ACTIVE_ARCH="YES", ENABLE_TESTABILITY="YES")
        elif project:
            settings.update(DEBUG_INFORMATION_FORMAT="dwarf-with-dsym",
                            SWIFT_COMPILATION_MODE="wholemodule", SWIFT_OPTIMIZATION_LEVEL="-O",
                            CODE_SIGN_INJECT_BASE_ENTITLEMENTS="NO")
        items.append(add("XCBuildConfiguration", buildSettings=settings, name=mode))
    return add("XCConfigurationList", buildConfigurations=items, defaultConfigurationIsVisible=0,
               defaultConfigurationName="Release")


def group(name, children):
    return add("PBXGroup", name=name, children=children, sourceTree="<group>")


def phase(kind, refs):
    files = [add("PBXBuildFile", fileRef=ref) for ref in refs]
    return add("PBX" + kind + "BuildPhase", buildActionMask=2147483647, files=files,
               runOnlyForDeploymentPostprocessing=0)


def scheme(name, target_id):
    root = ET.Element("Scheme", LastUpgradeVersion="1600", version="1.7")

    def reference(parent):
        ET.SubElement(parent, "BuildableReference", BuildableIdentifier="primary",
                      BlueprintIdentifier=target_id, BuildableName=name + ".app",
                      BlueprintName=name, ReferencedContainer="container:AEQ.xcodeproj")

    build = ET.SubElement(root, "BuildAction", parallelizeBuildables="YES",
                          buildImplicitDependencies="YES")
    entry = ET.SubElement(ET.SubElement(build, "BuildActionEntries"), "BuildActionEntry",
                          buildForTesting="YES", buildForRunning="YES", buildForProfiling="YES",
                          buildForArchiving="YES", buildForAnalyzing="YES")
    reference(entry)
    debugger = dict(selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB",
                    selectedLauncherIdentifier="Xcode.DebuggerFoundation.Launcher.LLDB")
    test = ET.SubElement(root, "TestAction", buildConfiguration="Debug",
                         shouldUseLaunchSchemeArgsEnv="YES", **debugger)
    ET.SubElement(test, "Testables")
    launch = ET.SubElement(root, "LaunchAction", buildConfiguration="Debug", launchStyle="0",
                           useCustomWorkingDirectory="NO", ignoresPersistentStateOnLaunch="NO",
                           debugDocumentVersioning="YES", allowLocationSimulation="YES", **debugger)
    profile = ET.SubElement(root, "ProfileAction", buildConfiguration="Release",
                            shouldUseLaunchSchemeArgsEnv="YES", useCustomWorkingDirectory="NO")
    for action in (launch, profile):
        reference(ET.SubElement(action, "BuildableProductRunnable", runnableDebuggingMode="0"))
    ET.SubElement(root, "AnalyzeAction", buildConfiguration="Debug")
    ET.SubElement(root, "ArchiveAction", buildConfiguration="Release", revealArchiveInOrganizer="YES")
    ET.indent(root, space="   ")
    ET.ElementTree(root).write(SCHEMES / (name + ".xcscheme"), encoding="UTF-8", xml_declaration=True)


def openstep(value, depth=0):
    lead = "\t" * depth
    if isinstance(value, dict):
        lines = [f"{openstep(k)} = {openstep(v, depth+1)};" for k, v in value.items()]
        start, end = "{", "}"
    elif isinstance(value, list):
        lines = [openstep(v, depth+1) + "," for v in value]
        start, end = "(", ")"
    else:
        text = str(value)
        return text if re.fullmatch(r"[a-zA-Z0-9_./]+", text) else json.dumps(text)
    return start + "\n" + "".join(lead + "\t" + line + "\n" for line in lines) + lead + end


paths = sorted(set(EXTRAS).union(*SOURCES.values()))
files = {p: add("PBXFileReference", lastKnownFileType=FILE_TYPES[Path(p).suffix], path=p,
                sourceTree="SOURCE_ROOT") for p in paths}
frameworks = {f: add("PBXFileReference", lastKnownFileType="wrapper.framework", name=f + ".framework",
                     path=f"System/Library/Frameworks/{f}.framework", sourceTree="SDKROOT")
              for f in sorted(set().union(*LINK.values()))}
APP_EXTENSIONS = {ISLAND, WIDGET}
products = {name: add("PBXFileReference", explicitFileType="wrapper.app-extension" if name in APP_EXTENSIONS else "wrapper.application", includeInIndex=0,
                      path=name + (".appex" if name in APP_EXTENSIONS else ".app"), sourceTree="BUILT_PRODUCTS_DIR") for name in SOURCES}
groups = [group(folder, [files[p] for p in paths if p.startswith(folder + "/")])
          for folder in ("Core", "Mac", "iOS")]
product_group = group("Products", list(products.values()))
groups.extend([group("Frameworks", list(frameworks.values())), product_group])
main = add("PBXGroup", children=groups, sourceTree="<group>")
targets = []
resources = {
    MAC: ["Mac/Assets.xcassets", "Core/Brand.xcassets", "Server/library.py"],
    WIDGET: ["Core/Brand.xcassets"],
    IOS: ["Core/Brand.xcassets", "iOS/Assets.xcassets", "iOS/PrivacyInfo.xcprivacy"],
    ISLAND: ["Core/Brand.xcassets"],
}
EMBED_EXTENSION = {MAC: WIDGET, IOS: ISLAND}
built_targets = {}
for name, sources in SOURCES.items():
    phases = [phase("Sources", [files[p] for p in sources]),
              phase("Frameworks", [frameworks[f] for f in LINK[name]]),
              phase("Resources", [files[path] for path in resources[name]])]
    dependencies = []
    if name in EMBED_EXTENSION:
        ext_name = EMBED_EXTENSION[name]
        dependencies.append(add("PBXTargetDependency", target=built_targets[ext_name]))
        plugin = add("PBXBuildFile", fileRef=products[ext_name],
                     settings={"ATTRIBUTES": ["RemoveHeadersOnCopy"]})
        phases.append(add("PBXCopyFilesBuildPhase", name="Embed App Extensions",
                          buildActionMask=2147483647, dstPath="", dstSubfolderSpec=13,
                          files=[plugin], runOnlyForDeploymentPostprocessing=0))
    target = add("PBXNativeTarget", buildConfigurationList=configurations(SETTINGS[name]),
                 buildPhases=phases, buildRules=[], dependencies=dependencies, name=name,
                 productName=name, productReference=products[name],
                 productType="com.apple.product-type.app-extension" if name in APP_EXTENSIONS
                 else "com.apple.product-type.application")
    targets.append(target)
    built_targets[name] = target
    if name not in APP_EXTENSIONS:
        scheme(name, target)

project = add("PBXProject", attributes=dict(BuildIndependentTargetsInParallel="YES",
              LastSwiftUpdateCheck=1600, LastUpgradeCheck=1600),
              buildConfigurationList=configurations(PROJECT, project=True),
              compatibilityVersion="Xcode 14.0", developmentRegion="en", hasScannedForEncodings=0,
              knownRegions=["en", "Base"], mainGroup=main, productRefGroup=product_group,
              projectDirPath="", projectRoot="", targets=targets)
pbx = dict(archiveVersion=1, classes={}, objectVersion=56, objects=objects, rootObject=project)
(OUT / "project.pbxproj").write_text("// !$*UTF8*$!\n" + openstep(pbx) + "\n", encoding="utf-8")
