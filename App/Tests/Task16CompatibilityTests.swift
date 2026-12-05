import XCTest
import AppKit
import AVFoundation
import Translation

final class Task16CompatibilityTests: XCTestCase {
    private func version(_ major: Int,_ minor: Int = 0) -> OperatingSystemVersion { .init(majorVersion: major,minorVersion: minor,patchVersion: 0) }
    private func forced() -> MacOSCompatibility { .configured(systemVersion: version(27),arguments: ["test","-ForceMacOS26Paths"]) }
    func testVersionBoundariesAndForceArgumentCoverEveryPath() {
        for (major,minor,modern,strategy) in [(26,0,false,false),(26,3,false,false),(26,4,false,true),(26,9,false,true),(27,0,true,true),(28,0,true,true)] {
            let normal = MacOSCompatibility.configured(systemVersion: version(major,minor),arguments: [])
            XCTAssertEqual(normal.usesExpandedStatusInterface,modern);XCTAssertEqual(normal.usesModernAudio,modern);XCTAssertEqual(normal.usesTranslationStrategy,strategy)
            let forced = MacOSCompatibility.configured(systemVersion: version(major,minor),arguments: ["test","-ForceMacOS26Paths"])
            XCTAssertFalse(forced.usesExpandedStatusInterface);XCTAssertFalse(forced.usesModernAudio);XCTAssertFalse(forced.usesTranslationStrategy)
        }
        XCTAssertTrue(MacOSCompatibility.configured(systemVersion: version(27),arguments: ["-ForceMacOS26PathsExtra"]).usesModernAudio)
    }
    @MainActor func testForcedLegacyButtonTogglesSamePanelBelowInjectedIcon() throws {
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: OxfordDictionary(disabled: true),keyProvider: { "" })
        #else
        let model = QueryModel(dictionary: try LocalTests().dictionary(),keyProvider: { "" })
        #endif
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Task16Panel-"+UUID().uuidString+".plist")
        let panel = QueryPanelController(model: model,preferences: PanelPreferences(store: PanelPreferenceFile(url: url)),kind: .menu)
        let screen = PanelScreen(frame: CGRect(x: -20000,y: -20000,width: 1440,height: 900),visibleFrame: CGRect(x: -20000,y: -20000,width: 1440,height: 875))
        let icon = CGRect(x: -19000,y: -19122,width: 24,height: 22)
        panel.anchor = { MenuPanelAnchor(rect: icon,screen: screen) }
        let interaction = StatusItemInteraction(compatibility: forced(),isVisible: { panel.window.isVisible },toggle: { panel.toggle() },ended: { panel.hide() })
        let button = NSButton(title: "fixture",target: nil,action: nil);interaction.installButtonAction(on: button)
        defer { panel.hide();panel.window.contentView = nil;try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(button.target === interaction);XCTAssertFalse(panel.window.isVisible)
        button.performClick(nil)
        XCTAssertTrue(panel.window.isVisible);XCTAssertEqual(panel.window.frame.width,360)
        XCTAssertEqual(panel.window.frame,PanelGeometry.menu(size: panel.window.frame.size,anchor: icon,screen: screen))
        XCTAssertLessThanOrEqual(panel.window.frame.maxY,icon.minY-6)
        button.performClick(nil);XCTAssertFalse(panel.window.isVisible)
    }
    @MainActor func testLegacyStatusMouseDownBeforeButtonActionClosesWithoutReopening() throws {
        #if !APP_STORE
        let model = QueryModel(dictionary: try LocalTests().dictionary(),oxford: OxfordDictionary(disabled: true),keyProvider: { "" })
        #else
        let model = QueryModel(dictionary: try LocalTests().dictionary(),keyProvider: { "" })
        #endif
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Task16Click-"+UUID().uuidString+".plist")
        let preferences = PanelPreferences(store: PanelPreferenceFile(url: url))
        let panel = QueryPanelController(model: model,preferences: preferences,kind: .menu)
        panel.window.setFrameOrigin(CGPoint(x: -20000,y: -20000))
        let interaction = StatusItemInteraction(compatibility: forced(),isVisible: { panel.window.isVisible },toggle: { panel.toggle() },ended: { panel.hide() })
        let button = NSButton(title: "fixture",target: nil,action: nil);interaction.installButtonAction(on: button)
        let buttonWindow = NSWindow(contentRect: CGRect(x: -19000,y: -19122,width: 24,height: 22),styleMask: [.borderless],backing: .buffered,defer: false)
        buttonWindow.isReleasedWhenClosed = false;buttonWindow.contentView = button;buttonWindow.orderFront(nil)
        let rect = buttonWindow.convertToScreen(button.convert(button.bounds,to: nil)),point = CGPoint(x: rect.midX,y: rect.midY)
        panel.ignoresOutsideClick = { [weak interaction] in interaction?.ignoresOutsideClick(at: $0) ?? false }
        defer { panel.hide();panel.window.contentView = nil;buttonWindow.orderOut(nil);buttonWindow.contentView = nil;try? FileManager.default.removeItem(at: url) }
        XCTAssertTrue(interaction.ignoresOutsideClick(at: point))
        panel.outsideMouseDown(at: point);XCTAssertFalse(panel.window.isVisible)
        button.performClick(nil)
        let opened = panel.window.isVisible
        panel.outsideMouseDown(at: point)
        let afterMouseDown = panel.window.isVisible
        panel.resignKey(mouseClickPoint: point);XCTAssertTrue(panel.window.isVisible)
        button.performClick(nil)
        XCTAssertEqual([opened,afterMouseDown,panel.window.isVisible],[true,true,false],"状态栏mouseDown应留给按钮动作，不能先关闭后重新打开")
        panel.outsideMouseDown(at: point);XCTAssertFalse(panel.window.isVisible)
        button.performClick(nil);panel.outsideMouseDown(at: point);XCTAssertTrue(panel.window.isVisible)
        let outside = CGPoint(x: rect.maxX+100,y: rect.minY)
        panel.outsideMouseDown(at: outside);XCTAssertFalse(panel.window.isVisible)
        button.performClick(nil);panel.resignKey(mouseClickPoint: nil);XCTAssertFalse(panel.window.isVisible)
        preferences.setPinned(true);button.performClick(nil)
        panel.outsideMouseDown(at: outside);XCTAssertTrue(panel.window.isVisible)
        button.performClick(nil);XCTAssertFalse(panel.window.isVisible)
        let modern = StatusItemInteraction(compatibility: .configured(systemVersion: version(27),arguments: []),isVisible: { panel.window.isVisible },toggle: { panel.toggle() },ended: { panel.hide() })
        modern.installButtonAction(on: button);XCTAssertFalse(modern.ignoresOutsideClick(at: point))
    }
    func testLegacyCopyOwnsInterleavedAndPlanarSamples() throws {
        for interleaved in [true,false] {
            let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatFloat32,sampleRate: 48000,channels: 2,interleaved: interleaved))
            let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format,frameCapacity: 32));input.frameLength = 32
            let buffers = UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList)
            for buffer in buffers { memset(buffer.mData,0,Int(buffer.mDataByteSize)) }
            input.floatChannelData![0][0] = 0.25
            let copy = try CaptionPCM.copy(input);input.floatChannelData![0][0] = 0.75
            XCTAssertEqual(copy.floatChannelData![0][0],0.25);XCTAssertEqual(copy.frameLength,32);XCTAssertEqual(copy.format,format)
        }
    }
    func testLegacyResamplingMaintainsRateChannelsAndSamplesAcrossCallbacks() throws {
        let source = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000,channels: 2)),target = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16000,channels: 1))
        let converter = CaptionPCMConverter(outputFormat: target)
        var frames = 0
        for _ in 0..<20 {
            let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: source,frameCapacity: 480));input.frameLength = 480
            for channel in 0..<2 { for frame in 0..<480 { input.floatChannelData![channel][frame] = 0.25 } }
            for output in try converter.convert(input) {
                XCTAssertEqual(output.format,target);frames += Int(output.frameLength)
                if output.frameLength > 64 { XCTAssertEqual(output.floatChannelData![0][64],0.25,accuracy: 0.01) }
            }
        }
        XCTAssertEqual(frames,3200,accuracy: 1)
    }
    func testForceFlagRunsLegacyAnalyzerConverterAndFormatInitializer() throws {
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16,sampleRate: 16000,channels: 1,interleaved: false))
        let converter = CaptionAnalyzerConverter(format: format,compatibility: forced())
        XCTAssertFalse(converter.usesModernConverter)
        let source = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 48000,channels: 2))
        let input = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: source,frameCapacity: 480));input.frameLength = 480
        for buffer in UnsafeMutableAudioBufferListPointer(input.mutableAudioBufferList) { memset(buffer.mData,0,Int(buffer.mDataByteSize)) }
        XCTAssertFalse(try converter.convert(input).isEmpty)
        let convertedFormat = try XCTUnwrap(CaptionPCM.format(format.formatDescription,compatibility: forced()))
        XCTAssertEqual(convertedFormat,format)
    }
    func testForceFlagUsesUnstrategizedLanguageDownloadConfiguration() {
        let source = Locale.Language(identifier: "en"),target = Locale.Language(identifier: "zh-Hans")
        XCTAssertEqual(CaptionAppleSession.configuration(source: source,target: target,compatibility: forced()),TranslationSession.Configuration(source: source,target: target))
    }
}
