import AppKit
import SwiftUI
import PhotoCore

@main
struct PhotoCopyApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var model = ImportModel()

    var body: some Scene {
        Window(tr("appTitle"), id: "main") {
            HomeView(model: model)
                .onAppear {
                    delegate.model = model
                    model.start()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands { CommandGroup(replacing: .newItem) {} }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: ImportModel?
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if model?.inspectionBusy == true {
            let notice = NSAlert()
            notice.messageText = tr("waitInspection")
            notice.informativeText = tr("quitAfterInspection")
            notice.runModal()
            return .terminateCancel
        }
        guard let model, model.busy else { return .terminateNow }
        let alert = NSAlert()
        alert.messageText = tr("quitTitle")
        alert.informativeText = tr("quitHint")
        alert.addButton(withTitle: tr("keepCopying"))
        alert.addButton(withTitle: tr("stopQuit"))
        guard alert.runModal() == .alertSecondButtonReturn else {
            sender.windows.first?.makeKeyAndOrderFront(nil)
            return .terminateCancel
        }
        model.stopCopy()
        Task {
            while model.busy { try? await Task.sleep(for: .milliseconds(100)) }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
