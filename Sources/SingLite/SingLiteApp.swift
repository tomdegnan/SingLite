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
            CommandMenu("控制") {
                Button(engine.isMonitoring ? "停止监听" : "开启监听") {
                    engine.toggleMonitoring()
                }
                .keyboardShortcut("m", modifiers: [])
                .disabled(engine.isTextInputFocused)

                Button(engine.isRecording ? "停止录歌" : "开始录歌") {
                    engine.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [])
                .disabled(engine.isTextInputFocused)

                Button(engine.isPlayingTimeline ? "暂停播放" : "播放双轨") {
                    engine.toggleTimelinePlayback()
                }
                .keyboardShortcut(.space, modifiers: [])
                .disabled(engine.isTextInputFocused || !engine.hasAnyTrackContent || engine.isRecording)

                Button("回到开头") {
                    engine.seekTimeline(to: engine.hasActiveTrim ? engine.trimStartTime : 0)
                }
                .keyboardShortcut(.return, modifiers: [])
                .disabled(engine.isTextInputFocused || !engine.hasAnyTrackContent || engine.isRecording)

                Button("快退 5 秒") {
                    engine.seekTimeline(to: engine.timelineCurrentTime - 5)
                }
                .keyboardShortcut(.leftArrow, modifiers: [])
                .disabled(engine.isTextInputFocused || !engine.hasAnyTrackContent || engine.isRecording)

                Button("快进 5 秒") {
                    engine.seekTimeline(to: engine.timelineCurrentTime + 5)
                }
                .keyboardShortcut(.rightArrow, modifiers: [])
                .disabled(engine.isTextInputFocused || !engine.hasAnyTrackContent || engine.isRecording)

                Divider()

                Button("显示 / 隐藏歌词") {
                    NotificationCenter.default.post(name: .singLiteToggleLyrics, object: nil)
                }
                .keyboardShortcut("l", modifiers: [.command])

                Button(engine.isEditMode ? "关闭剪辑模式" : "开启剪辑模式") {
                    engine.isEditMode.toggle()
                }
                .keyboardShortcut("c", modifiers: [])
                .disabled(engine.isTextInputFocused || !engine.hasAnyTrackContent || engine.isRecording)

                Button("将当前位置设为裁剪起点") {
                    engine.isEditMode = true
                    engine.setTrimStartAtPlayhead()
                }
                .keyboardShortcut("i", modifiers: [])
                .disabled(engine.isTextInputFocused || !engine.hasAnyTrackContent || engine.isRecording)

                Button("将当前位置设为裁剪终点") {
                    engine.isEditMode = true
                    engine.setTrimEndAtPlayhead()
                }
                .keyboardShortcut("o", modifiers: [])
                .disabled(engine.isTextInputFocused || !engine.hasAnyTrackContent || engine.isRecording)

                Button("撤销裁剪") {
                    engine.undoTrim()
                }
                .keyboardShortcut("z", modifiers: [.command])
                .disabled(!engine.canUndoTrim || engine.isRecording)

                Divider()

                Button("导入伴奏轨…") {
                    NotificationCenter.default.post(name: .singLiteImportBacking, object: nil)
                }
                .keyboardShortcut("o", modifiers: [.command])

                Button("导出成品…") {
                    NotificationCenter.default.post(name: .singLiteExportMix, object: nil)
                }
                .keyboardShortcut("e", modifiers: [.command])
                .disabled(!engine.hasRecordedVocal || engine.isRecording || engine.isExporting)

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
