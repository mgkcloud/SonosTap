import SwiftUI

@main
struct SonosTapApp: App {
    @StateObject private var streamer = SonosTapStreamer()
    
    var body: some Scene {
        MenuBarExtra {
            MenuBarView(streamer: streamer)
        } label: {
            Image(systemName: streamer.isStreaming ? "speaker.wave.2.fill" : "speaker.slash")
                .symbolRenderingMode(.hierarchical)
        }
        .menuBarExtraStyle(.menu)
    }
}
