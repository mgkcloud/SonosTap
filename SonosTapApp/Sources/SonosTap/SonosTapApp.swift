import SwiftUI

@main
struct SonosTapApp: App {
    @StateObject private var streamer = SonosTapStreamer()
    
    var body: some Scene {
        MenuBarExtra {
            MenuBarView(streamer: streamer)
        } label: {
            switch streamer.streamState {
            case .idle:
                Image(systemName: "speaker.slash")
                    .symbolRenderingMode(.hierarchical)
            case .connecting, .stopping:
                Image(systemName: "speaker.badge.exclamationmark")
                    .symbolRenderingMode(.hierarchical)
            case .streaming:
                Image(systemName: "speaker.wave.2.fill")
                    .symbolRenderingMode(.hierarchical)
            }
        }
        .menuBarExtraStyle(.menu)
    }
}
