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
        .windowResizability(.contentSize)
        .commands {
            CommandMenu("监听") {
                Button(engine.isMonitoring ? "停止监听" : "开启监听") {
                    engine.toggleMonitoring()
                }
                .keyboardShortcut("m", modifiers: [.command])

                Button("刷新音频设备") {
                    engine.refreshDevices(initialLoad: false)
                }
                .keyboardShortcut("r", modifiers: [.command])

                Divider()

                Button("恢复默认人声参数") {
                    engine.resetToDefaults()
                }
                .keyboardShortcut("0", modifiers: [.command, .option])
            }
        }
    }
}
