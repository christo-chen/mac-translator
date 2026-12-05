#!/usr/bin/env python3
"""Generate a standard Xcode project using only the Python standard library.
Run after adding source files; no build-time generator or dependency is needed.
Hostless XCTest compiles the shared non-UI sources, without launching the App.
"""
from pathlib import Path
import hashlib
app = Path(__file__).resolve().parents[1]
objects = {}
def uid(name): return hashlib.sha1(name.encode()).hexdigest()[:24].upper()
def add(name, value): objects[uid(name)] = value; return uid(name)
def arr(values): return '(' + ', '.join(values) + ',)' if values else '()'
def quote(s): return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
def ref(path, kind='sourcecode.swift'):
    return add('file:'+path, '{isa = PBXFileReference; lastKnownFileType = '+kind+'; path = '+quote(path)+'; sourceTree = "<group>";}')
sources = sorted(str(p.relative_to(app)) for p in (app/'Sources').rglob('*.swift'))
# Tests compile core logic and service adapters, but no application entry point or UI.
core = [p for p in sources if '/App/' not in p and ('/Panel/' not in p or p.endswith(('ChatModel.swift','LibraryModel.swift','ResultCopy.swift','QueryModel.swift','WordDetailModel.swift','WordDetailView.swift','QueryView.swift','QueryPanel.swift','StatusItemInteraction.swift','PanelGeometry.swift','PanelPreferences.swift','TextTranslationModel.swift','DocumentTranslationModel.swift','CaptionModel.swift','CaptionScheduling.swift','CaptionTextLayout.swift','ChineseQueryView.swift','MarkdownPresentation.swift','DictionaryHints.swift','OpenDictionaryViews.swift','DictionaryGuide.swift','SettingsView.swift','UITestSupport.swift','Theme.swift','DictionaryPresentation.swift','PanelOverview.swift')))]
tests = sorted(str(p.relative_to(app)) for p in (app/'Tests').glob('*.swift'))
uitests = sorted(str(p.relative_to(app)) for p in (app/'UITests').glob('*.swift'))
shots = sorted(str(p.relative_to(app)) for p in (app/'RealDictionaryUITests').glob('*.swift'))
shots_support = ['RealDictionaryUITests/DictionaryShotScroll.swift']
files = {p:ref(p) for p in sources+tests+uitests+shots}
resource = ref('Resources/ecdict.sqlite', 'file')
icon = ref('Resources/AppIcon.icns', 'image.icns')
wordnet = ref('Resources/wordnet.sqlite','file')
cedict = ref('Resources/cedict.sqlite','file')
licenses = ref('Resources/Licenses','folder')
config = ref('Config/Base.xcconfig', 'text.xcconfig')
app_product = add('app-product', '{isa = PBXFileReference; explicitFileType = wrapper.application; path = MacTranslator.app; sourceTree = BUILT_PRODUCTS_DIR;}')
test_product = add('test-product', '{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = MacTranslatorTests.xctest; sourceTree = BUILT_PRODUCTS_DIR;}')
ui_product = add('ui-product', '{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = MacTranslatorUITests.xctest; sourceTree = BUILT_PRODUCTS_DIR;}')
shots_product = add('shots-product', '{isa = PBXFileReference; explicitFileType = wrapper.cfbundle; path = MacTranslatorRealShots.xctest; sourceTree = BUILT_PRODUCTS_DIR;}')
def buildfiles(target, paths):
    return [add(target+':'+p, '{isa = PBXBuildFile; fileRef = '+files[p]+';}') for p in paths]
app_sources = add('app-sources', '{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = '+arr(buildfiles('app',sources))+'; runOnlyForDeploymentPostprocessing = 0;}')
test_sources = add('test-sources', '{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = '+arr(buildfiles('test',core+tests+shots_support))+'; runOnlyForDeploymentPostprocessing = 0;}')
ui_sources = add('ui-sources', '{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = '+arr(buildfiles('ui',uitests))+'; runOnlyForDeploymentPostprocessing = 0;}')
shots_sources = add('shots-sources', '{isa = PBXSourcesBuildPhase; buildActionMask = 2147483647; files = '+arr(buildfiles('shots',shots))+'; runOnlyForDeploymentPostprocessing = 0;}')
rbuild = add('res-build', '{isa = PBXBuildFile; fileRef = '+resource+';}')
ibuild = add('icon-build', '{isa = PBXBuildFile; fileRef = '+icon+';}')
open_resources = [add('resource:'+name, '{isa = PBXBuildFile; fileRef = '+value+';}') for name,value in [('wordnet',wordnet),('cedict',cedict),('licenses',licenses)]]
store_resource_paths = ['Resources/PrivacyInfo.xcprivacy', 'Resources/en.lproj', 'Resources/zh-Hans.lproj']
for p in store_resource_paths:
    files[p] = ref(p, 'folder' if p.endswith('.lproj') else 'text.xml')
store_copy_script = """if [ "$CONFIGURATION" = AppStore ]; then
    resources="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH"
    mkdir -p "$resources/en.lproj" "$resources/zh-Hans.lproj"
    cp "$SRCROOT/Resources/PrivacyInfo.xcprivacy" "$resources/"
    for language in en zh-Hans; do
        cp "$SRCROOT/Resources/$language.lproj/ServicesMenu.strings" "$resources/$language.lproj/"
    done
fi"""
store_copy = add('store-resources', '{isa = PBXShellScriptBuildPhase; name = "App Store resources"; alwaysOutOfDate = 1; buildActionMask = 2147483647; files = (); shellPath = /bin/sh; shellScript = '+quote("set -e\n"+store_copy_script)+'; runOnlyForDeploymentPostprocessing = 0;}')
resources = add('resources', '{isa = PBXResourcesBuildPhase; buildActionMask = 2147483647; files = '+arr([rbuild,ibuild]+open_resources)+'; runOnlyForDeploymentPostprocessing = 0;}')
prepare = add('prepare','{isa = PBXShellScriptBuildPhase; buildActionMask = 2147483647; files = (); inputPaths = ("$(SRCROOT)/../LICENSE", "$(SRCROOT)/../THIRD_PARTY_NOTICES.md","$(SRCROOT)/scripts/prepare.sh", "$(SRCROOT)/Tools/OpenDictionaryBuild.py", "$(SRCROOT)/Sources/Engines/ChineseReverseIndex.swift",); outputPaths = ("$(SRCROOT)/Resources/Licenses/APP-MIT.txt", "$(SRCROOT)/Resources/Licenses/THIRD_PARTY_NOTICES.md","$(SRCROOT)/Resources/ecdict.sqlite", "$(SRCROOT)/Resources/wordnet.sqlite", "$(SRCROOT)/Resources/cedict.sqlite", "$(SRCROOT)/Resources/Licenses/build-info.json", "$(SRCROOT)/Resources/AppIcon.icns",); shellPath = /bin/bash; shellScript = "bash \\\"$SRCROOT/scripts/prepare.sh\\\""; runOnlyForDeploymentPostprocessing = 0;}')
products = add('products', '{isa = PBXGroup; children = '+arr([app_product,test_product,ui_product,shots_product])+'; name = Products; sourceTree = "<group>";}')
group = add('root-group', '{isa = PBXGroup; children = '+arr(list(files.values())+[resource,wordnet,cedict,licenses,icon,config,products])+'; sourceTree = "<group>";}')
def configlist(name, extra):
    cs=[]
    for mode in (['Debug','Release'] if name == 'shots' else ['Debug','Release','AppStore']):
        settings={'SWIFT_OPTIMIZATION_LEVEL':'-Onone' if mode=='Debug' else '-O', 'DEBUG_INFORMATION_FORMAT':'dwarf', 'ONLY_ACTIVE_ARCH':'YES', 'SDKROOT':'macosx', 'ENABLE_USER_SCRIPT_SANDBOXING':'NO', **extra}
        if mode=='Debug': settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS']='DEBUG'
        if mode == 'AppStore':
            settings['SWIFT_ACTIVE_COMPILATION_CONDITIONS'] = 'APP_STORE DEBUG APPSTORE_UNIT_TESTS' if name == 'test' else 'APP_STORE DEBUG' if name == 'ui' else 'APP_STORE $(APPSTORE_TEST_FLAGS)'
            if name == 'app':
                settings.update(PRODUCT_NAME='MacTranslatorAppStore', PRODUCT_BUNDLE_IDENTIFIER='$(APPSTORE_BUNDLE_ID)',
                                INFOPLIST_FILE='Config/Info-AppStore.plist', CODE_SIGN_ENTITLEMENTS='$(APPSTORE_APP_ENTITLEMENTS)',
                                APPSTORE_APP_ENTITLEMENTS='Config/AppStore.entitlements',
                                APPSTORE_APP_SANDBOX='YES', ENABLE_APP_SANDBOX='$(APPSTORE_APP_SANDBOX)',
                                CODE_SIGN_IDENTITY='-', DEVELOPMENT_TEAM='', UPDATE_REPOSITORY='',
                                OTHER_SWIFT_FLAGS='$(inherited) -debug-prefix-map "$(PROJECT_DIR)=/src/MacTranslator" -file-prefix-map "$(PROJECT_DIR)=/src/MacTranslator"',
                                STRIP_INSTALLED_PRODUCT='YES', DEPLOYMENT_POSTPROCESSING='YES', STRIP_STYLE='all')
        cs.append(add(name+mode,'{isa = XCBuildConfiguration; baseConfigurationReference = '+config+'; buildSettings = {'+' '.join(k+' = '+quote(v)+';' for k,v in settings.items())+'}; name = '+mode+';}'))
    return add(name+'-configs','{isa = XCConfigurationList; buildConfigurations = '+arr(cs)+'; defaultConfigurationIsVisible = 0; defaultConfigurationName = Release;}')
app_configs=configlist('app', {'PRODUCT_NAME':'MacTranslator','PRODUCT_BUNDLE_IDENTIFIER':'com.cwz.mac-translator','INFOPLIST_FILE':'Config/Info.plist','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/../Frameworks'})
test_configs=configlist('test', {'PRODUCT_NAME':'MacTranslatorTests','PRODUCT_BUNDLE_IDENTIFIER':'com.cwz.mac-translator.tests','GENERATE_INFOPLIST_FILE':'YES','CODE_SIGNING_ALLOWED':'NO'})
ui_configs=configlist('ui', {'PRODUCT_NAME':'MacTranslatorUITests','PRODUCT_BUNDLE_IDENTIFIER':'com.cwz.mac-translator.uitests','GENERATE_INFOPLIST_FILE':'YES','TEST_TARGET_NAME':'MacTranslator','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/../Frameworks @loader_path/../Frameworks'})
shots_configs=configlist('shots', {'PRODUCT_NAME':'MacTranslatorRealShots','PRODUCT_BUNDLE_IDENTIFIER':'com.cwz.mac-translator.realshots','GENERATE_INFOPLIST_FILE':'YES','TEST_TARGET_NAME':'MacTranslator','LD_RUNPATH_SEARCH_PATHS':'$(inherited) @executable_path/../Frameworks @loader_path/../Frameworks'})
project_configs=configlist('project', {})
app_target=add('app-target','{isa = PBXNativeTarget; buildConfigurationList = '+app_configs+'; buildPhases = '+arr([prepare,app_sources,resources,store_copy])+'; buildRules = (); dependencies = (); name = MacTranslator; productName = MacTranslator; productReference = '+app_product+'; productType = "com.apple.product-type.application";}')
test_target=add('test-target','{isa = PBXNativeTarget; buildConfigurationList = '+test_configs+'; buildPhases = '+arr([test_sources])+'; buildRules = (); dependencies = (); name = MacTranslatorTests; productName = MacTranslatorTests; productReference = '+test_product+'; productType = "com.apple.product-type.bundle.unit-test";}')
proxy=add('ui-app-proxy','{isa = PBXContainerItemProxy; containerPortal = '+uid('project')+'; proxyType = 1; remoteGlobalIDString = '+app_target+'; remoteInfo = MacTranslator;}')
dependency=add('ui-app-dependency','{isa = PBXTargetDependency; target = '+app_target+'; targetProxy = '+proxy+';}')
ui_target=add('ui-target','{isa = PBXNativeTarget; buildConfigurationList = '+ui_configs+'; buildPhases = '+arr([ui_sources])+'; buildRules = (); dependencies = '+arr([dependency])+'; name = MacTranslatorUITests; productName = MacTranslatorUITests; productReference = '+ui_product+'; productType = "com.apple.product-type.bundle.ui-testing";}')
shots_target=add('shots-target','{isa = PBXNativeTarget; buildConfigurationList = '+shots_configs+'; buildPhases = '+arr([shots_sources])+'; buildRules = (); dependencies = '+arr([dependency])+'; name = MacTranslatorRealShots; productName = MacTranslatorRealShots; productReference = '+shots_product+'; productType = \"com.apple.product-type.bundle.ui-testing\";}')
project=add('project','{isa = PBXProject; attributes = {LastUpgradeCheck = 2700;}; buildConfigurationList = '+project_configs+'; compatibilityVersion = "Xcode 14.0"; developmentRegion = en; knownRegions = (en, Base,); mainGroup = '+group+'; productRefGroup = '+products+'; projectDirPath = ""; projectRoot = ""; targets = '+arr([app_target,test_target,ui_target,shots_target])+';}')
(app/'MacTranslator.xcodeproj/project.pbxproj').write_text('// !$*UTF8*$!\n{archiveVersion = 1; classes = {}; objectVersion = 56; objects = {\n'+'\n'.join(k+' = '+v+';' for k,v in objects.items())+'\n}; rootObject = '+project+';}\n')
(app/'MacTranslator.xcodeproj/xcshareddata/xcschemes/MacTranslator.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
<BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_target}" BuildableName="MacTranslator.app" BlueprintName="MacTranslator" ReferencedContainer="container:MacTranslator.xcodeproj"/></BuildActionEntry>
</BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{test_target}" BuildableName="MacTranslatorTests.xctest" BlueprintName="MacTranslatorTests" ReferencedContainer="container:MacTranslator.xcodeproj"/></TestableReference></Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_target}" BuildableName="MacTranslator.app" BlueprintName="MacTranslator" ReferencedContainer="container:MacTranslator.xcodeproj"/></BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release"/><AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>''')

(app/'MacTranslator.xcodeproj/xcshareddata/xcschemes/MacTranslatorUI.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2700" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries>
<BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{app_target}" BuildableName="MacTranslator.app" BlueprintName="MacTranslator" ReferencedContainer="container:MacTranslator.xcodeproj"/></BuildActionEntry>
<BuildActionEntry buildForTesting="YES" buildForRunning="NO" buildForProfiling="NO" buildForArchiving="NO" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{ui_target}" BuildableName="MacTranslatorUITests.xctest" BlueprintName="MacTranslatorUITests" ReferencedContainer="container:MacTranslator.xcodeproj"/></BuildActionEntry>
</BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" shouldUseLaunchSchemeArgsEnv="NO"><Testables><TestableReference skipped="NO" parallelizable="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{ui_target}" BuildableName="MacTranslatorUITests.xctest" BlueprintName="MacTranslatorUITests" ReferencedContainer="container:MacTranslator.xcodeproj"/></TestableReference></Testables></TestAction>
</Scheme>''')

# Dedicated real-data target is absent from the regular UI scheme/catalogue.
shots_scheme = (app/'MacTranslator.xcodeproj/xcshareddata/xcschemes/MacTranslatorUI.xcscheme').read_text().replace(ui_target,shots_target).replace('MacTranslatorUITests','MacTranslatorRealShots')
(app/'MacTranslator.xcodeproj/xcshareddata/xcschemes/MacTranslatorRealShots.xcscheme').write_text(shots_scheme)
