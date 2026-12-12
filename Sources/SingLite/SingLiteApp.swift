import AppKit
import SwiftUI

final class SingLiteAppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}

@main
struct SingLiteApp: App {
    @NSApplicationDelegateAdaptor(SingLiteAppDelegate.self) private var appDelegate
    @State private var engine = VocalMonitorEngine()

    var body: some Scene {
        Window("SingLite", id: "main") {
            ContentView(engine: engine)
        }
        .defaultSize(width: 960, height: 560)
        .commands {
            CommandMenu("监听与录歌") {
                Button(engine.isMonitoring ? "停止监听" : "开启监听") {
                    engine.toggleMonitoring()
                }
                .keyboardShortcut("m", modifiers: [.command])

                Button(engine.isPlayingTimeline ? "暂停播放" : "播放双轨") {
                    engine.toggleTimelinePlayback()
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(!engine.hasAnyTrackContent || engine.isRecording)

                Button("回到开头") {
                    engine.seekTimeline(to: 0)
                }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(!engine.hasAnyTrackContent || engine.isRecording)

                Button(engine.isRecording ? "停止录歌" : "开始录歌") {
                    engine.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command, .shift])

                Button("导入伴奏轨…") {
                    NotificationCenter.default.post(name: .singLiteImportBacking, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Divider()

                Button("刷新音频设备") {
                    engine.refreshDevices(initialLoad: false)
                }
                .keyboardShortcut("r", modifiers: [.command])

                Button("恢复默认人声参数") {
                    engine.resetToDefaults()
                }
                .keyboardShortcut("0", modifiers: [.command, .option])
            }
        }
    }
}
