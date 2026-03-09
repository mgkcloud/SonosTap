import SwiftUI

struct MenuBarView: View {
    @ObservedObject var streamer: SonosTapStreamer
    
    var body: some View {
        // Toggle
        Button {
            if streamer.isStreaming {
                streamer.stop()
            } else {
                streamer.start()
            }
        } label: {
            Label(
                streamer.isStreaming ? "Stop Streaming" : "Start Streaming",
                systemImage: streamer.isStreaming ? "stop.circle.fill" : "play.circle.fill"
            )
        }
        .keyboardShortcut("s")
        
        Divider()
        
        // Status
        if streamer.isStreaming {
            Label("Streaming to Sonos", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text("Codec: AAC 256kbps")
                .font(.caption)
        } else {
            Label("Not streaming", systemImage: "minus.circle")
                .foregroundStyle(.secondary)
        }
        
        Divider()
        
        // Volume
        Text("Sonos Volume: \(streamer.sonosVolume)%")
            .font(.caption)
        
        Button {
            streamer.adjustVolume(delta: 5)
        } label: {
            Label("Volume Up", systemImage: "speaker.plus.fill")
        }
        .keyboardShortcut("+")
        
        Button {
            streamer.adjustVolume(delta: -5)
        } label: {
            Label("Volume Down", systemImage: "speaker.minus.fill")
        }
        .keyboardShortcut("-")
        
        Divider()
        
        // Info
        Text("Sonos: \(streamer.sonosIP)")
            .font(.caption)
            .foregroundStyle(.secondary)
        
        Divider()
        
        Button("Quit SonosTap") {
            if streamer.isStreaming { streamer.stop() }
            NSApplication.shared.terminate(nil)
        }
        .keyboardShortcut("q")
    }
}
