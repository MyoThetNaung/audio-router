import AppKit
import SwiftUI

final class AudioRouterDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        if let icon = SpeakerIconFile.applicationImage() {
            NSApp.applicationIconImage = icon
        }
        NSApp.activate()
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeKey {
                window.makeKeyAndOrderFront(nil)
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        NSApp.activate()
        if !flag {
            for window in NSApp.windows where window.canBecomeKey {
                window.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        RouteStore.shared.stopAll()
    }
}

struct AudioRouterApp: App {
    @NSApplicationDelegateAdaptor(AudioRouterDelegate.self) private var delegate
    @ObservedObject private var store = RouteStore.shared

    var body: some Scene {
        Window("Audio Router", id: "main") {
            MixerView(store: store)
                .frame(minWidth: 860, minHeight: 720)
        }
        .defaultSize(width: 960, height: 760)
        .windowResizability(.contentMinSize)
        .windowStyle(.hiddenTitleBar)
        .defaultLaunchBehavior(.presented)

        MenuBarExtra {
            MixerMenu(store: store)
        } label: {
            BrandMark(tile: false)
                .frame(width: 16, height: 16)
                .accessibilityLabel("Audio Router")
        }
        .menuBarExtraStyle(.window)
    }
}

public enum AudioRouterLaunch {
    public static func start() {
        BrandFont.register()
        AudioRouterApp.main()
    }
}
