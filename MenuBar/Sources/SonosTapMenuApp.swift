import SwiftUI
import AppKit

@main
struct SonosTapMenuApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    
    var body: some Scene {
        Settings { EmptyView() }
    }
}

class AppDelegate: NSObject, NSApplicationDelegate {
    var statusItem: NSStatusItem!
    var streamer: SonosTapStreamer!
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Hide dock icon
        NSApp.setActivationPolicy(.accessory)
        
        streamer = SonosTapStreamer()
        
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateIcon()
        
        let menu = NSMenu()
        
        let toggleItem = NSMenuItem(title: "Start Streaming", action: #selector(toggleStreaming), keyEquivalent: "s")
        toggleItem.target = self
        menu.addItem(toggleItem)
        
        menu.addItem(NSMenuItem.separator())
        
        // Volume submenu
        let volUp = NSMenuItem(title: "Volume Up", action: #selector(volumeUp), keyEquivalent: "+")
        volUp.target = self
        menu.addItem(volUp)
        
        let volDown = NSMenuItem(title: "Volume Down", action: #selector(volumeDown), keyEquivalent: "-")
        volDown.target = self
        menu.addItem(volDown)
        
        menu.addItem(NSMenuItem.separator())
        
        let statusItem2 = NSMenuItem(title: "Sonos: 10.10.0.76", action: nil, keyEquivalent: "")
        statusItem2.isEnabled = false
        menu.addItem(statusItem2)
        
        let codecItem = NSMenuItem(title: "Codec: AAC 256k", action: nil, keyEquivalent: "")
        codecItem.isEnabled = false
        menu.addItem(codecItem)
        
        menu.addItem(NSMenuItem.separator())
        
        let quitItem = NSMenuItem(title: "Quit SonosTap", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quitItem)
        
        statusItem.menu = menu
    }
    
    func updateIcon() {
        if let button = statusItem.button {
            let symbolName = streamer.isStreaming ? "speaker.wave.2.fill" : "speaker.slash.fill"
            let image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "SonosTap")
            image?.isTemplate = true
            button.image = image
        }
    }
    
    func updateMenu() {
        guard let menu = statusItem.menu, let toggleItem = menu.items.first else { return }
        toggleItem.title = streamer.isStreaming ? "Stop Streaming" : "Start Streaming"
    }
    
    @objc func toggleStreaming() {
        if streamer.isStreaming {
            streamer.stop()
        } else {
            streamer.start()
        }
        updateIcon()
        updateMenu()
    }
    
    @objc func volumeUp() {
        streamer.adjustVolume(delta: 5)
    }
    
    @objc func volumeDown() {
        streamer.adjustVolume(delta: -5)
    }
}
