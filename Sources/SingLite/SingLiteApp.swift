import AppKit
import SwiftUI

final class SingLiteAppDelegate: NSObject, NSApplicationDelegate {
    private var keyMonitor: Any?
    weak var engine: VocalMonitorEngine?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        installResponderSafeShortcutMonitor()
    }

    func applicationWillTerminate(_ notification: Notification) {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let engine else { return .terminateNow }
        return confirmDiscardUnexportedRecordingIfNeeded(engine: engine) ? .terminateNow : .terminateCancel
    }

    @MainActor
    func confirmDiscardUnexportedRecordingIfNeeded(engine: VocalMonitorEngine) -> Bool {
        guard engine.isRecording || engine.hasUnexportedRecording else {
            return true
        }
        let L = engine.language
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L.t("当前人声录音尚未导出", "Vocal Recording Not Exported")
        alert.informativeText = L.t(
            "退出后这段未导出的贴唱人声将会丢失。确定要直接退出吗？",
            "Your recorded vocal take hasn't been exported yet and will be lost if you quit."
        )
        alert.addButton(withTitle: L.t("留在此页", "Keep Open"))
        alert.addButton(withTitle: L.t("不保存并退出", "Quit Without Exporting"))

        let response = alert.runModal()
        if response == .alertSecondButtonReturn {
            engine.hasUnexportedRecording = false
            return true
        }
        return false
    }

    /// Handles bare single-key DAW shortcuts ONLY when no text field / text view has keyboard focus.
    /// Guarantees typing in Lyrics Search, Save Preset, or Paste Lyrics can NEVER trigger shortcuts.
    private func installResponderSafeShortcutMonitor() {
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, let engine = self.engine else { return event }

            // Let all Cmd/Opt/Ctrl combinations go through standard macOS menu shortcuts
            let blockedMods: NSEvent.ModifierFlags = [.command, .option, .control]
            if !event.modifierFlags.intersection(blockedMods).isEmpty {
                return event
            }

            // Never intercept keys if any text input / field editor or modal sheet has focus
            if engine.isTextInputFocused {
                return event
            }
            if let keyWindow = NSApp.keyWindow {
                if keyWindow.sheetParent != nil {
                    return event
                }
                if let responder = keyWindow.firstResponder,
                   responder is NSText || responder is NSTextView || responder is NSTextField {
                    return event
                }
            }

            // Special keys by keyCode: Space (49), Return (36), Left (123), Right (124), Esc (53)
            switch event.keyCode {
            case 53: // Escape cancels active pre-record countdown
                if engine.recordingCountdown != nil {
                    engine.cancelCountdown()
                    return nil
                }
            case 49: // Space
                guard engine.hasAnyTrackContent, !engine.isRecording else { return nil }
                engine.toggleTimelinePlayback()
                return nil
            case 36: // Return
                guard engine.hasAnyTrackContent, !engine.isRecording else { return nil }
                engine.seekTimeline(to: engine.hasActiveTrim ? engine.trimStartTime : 0)
                return nil
            case 123: // Left Arrow
                guard engine.hasAnyTrackContent, !engine.isRecording else { return nil }
                engine.seekTimeline(to: engine.timelineCurrentTime - 5)
                return nil
            case 124: // Right Arrow
                guard engine.hasAnyTrackContent, !engine.isRecording else { return nil }
                engine.seekTimeline(to: engine.timelineCurrentTime + 5)
                return nil
            default:
                break
            }

            guard let chars = event.charactersIgnoringModifiers?.lowercased(), chars.count == 1 else {
                return event
            }

            switch chars {
            case "m":
                engine.toggleMonitoring()
                return nil
            case "r":
                engine.toggleRecording()
                return nil
            case "c":
                guard engine.hasAnyTrackContent, !engine.isRecording else { return nil }
                engine.isEditMode.toggle()
                return nil
            case "i":
                guard engine.hasAnyTrackContent, !engine.isRecording else { return nil }
                engine.isEditMode = true
                engine.setTrimStartAtPlayhead()
                return nil
            case "o":
                guard engine.hasAnyTrackContent, !engine.isRecording else { return nil }
                engine.isEditMode = true
                engine.setTrimEndAtPlayhead()
                return nil
            default:
                return event
            }
        }
    }
}

@main
struct SingLiteApp: App {
    @NSApplicationDelegateAdaptor(SingLiteAppDelegate.self) private var appDelegate
    @State private var engine = VocalMonitorEngine()

    var body: some Scene {
        Window("SingLite", id: "main") {
            ContentView(engine: engine)
                .onAppear {
                    appDelegate.engine = engine
                }
        }
        .defaultSize(width: 960, height: 580)
        .commands {
            let L = engine.language
            CommandMenu(L.t("控制", "Studio")) {
                Button(engine.isMonitoring ? L.t("停止监听 (M)", "Stop Monitor (M)") : L.t("开启监听 (M)", "Start Monitor (M)")) {
                    engine.toggleMonitoring()
                }

                Button(engine.isRecording ? L.t("停止录歌 (R)", "Stop Recording (R)") : L.t("开始录歌 (R)", "Start Recording (R)")) {
                    engine.toggleRecording()
                }

                Button(engine.isPlayingTimeline ? L.t("暂停播放 (Space)", "Pause (Space)") : L.t("播放伴奏 / 回放 (Space)", "Play (Space)")) {
                    engine.toggleTimelinePlayback()
                }
                .disabled(!engine.hasAnyTrackContent || engine.isRecording)

                Button(L.t("回到开头 (Return)", "Rewind to Start (Return)")) {
                    engine.seekTimeline(to: engine.hasActiveTrim ? engine.trimStartTime : 0)
                }
                .disabled(!engine.hasAnyTrackContent || engine.isRecording)

                Divider()

                Button(L.t("显示 / 隐藏歌词", "Show / Hide Lyrics")) {
                    NotificationCenter.default.post(name: .singLiteToggleLyrics, object: nil)
                }
                .keyboardShortcut("l", modifiers: [.command])

                Button(L.t("撤销上一步", "Undo")) {
                    engine.performUndo()
                }
                .keyboardShortcut("z", modifiers: [.command])
                .disabled(!engine.canUndo || engine.isRecording)

                Divider()

                Button(L.t("导入伴奏轨…", "Import Backing Track…")) {
                    NotificationCenter.default.post(name: .singLiteImportBacking, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button(L.t("导出成品…", "Export…")) {
                    NotificationCenter.default.post(name: .singLiteExportMix, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(!engine.hasRecordedVocal || engine.isRecording || engine.isExporting)

                Divider()

                Button(L.t("刷新音频设备", "Refresh Audio Devices")) {
                    engine.refreshDevices(initialLoad: false)
                }
                .keyboardShortcut("r", modifiers: [.command])

                Button(L.t("恢复默认人声参数", "Reset Vocal Defaults")) {
                    engine.resetToDefaults()
                }
                .keyboardShortcut("0", modifiers: [.command, .option])

                Divider()

                Button(L.t("欢迎页面…", "Welcome to SingLite…")) {
                    NotificationCenter.default.post(name: .singLiteShowWelcome, object: nil)
                }
            }
        }
    }
}
