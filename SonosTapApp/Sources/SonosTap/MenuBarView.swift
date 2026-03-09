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
        .disabled(streamer.streamState == .connecting || streamer.streamState == .stopping)
        
        Divider()
        
        // Status
        switch streamer.streamState {
        case .idle:
            Label("Not streaming", systemImage: "minus.circle")
                .foregroundStyle(.secondary)
        case .connecting:
            Label("Connecting to Sonos...", systemImage: "antenna.radiowaves.left.and.right")
                .foregroundStyle(.orange)
        case .streaming:
            Label("Streaming to Sonos", systemImage: "checkmark.circle.fill")
                .foregroundStyle(.green)
            Text("AAC 256kbps via Proxy Audio Device")
                .font(.caption)
                .foregroundStyle(.secondary)
        case .stopping:
            Label("Stopping...", systemImage: "hourglass")
                .foregroundStyle(.orange)
        }
        
        Divider()
        
        // Volume with sync indicator
        HStack {
            Text("Sonos Volume: \(streamer.sonosVolume)%")
                .font(.caption)
            if streamer.volumeSyncEnabled {
                Text("(synced)")
                    .font(.caption2)
                    .foregroundStyle(.green)
            }
        }
        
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
        
        Toggle("Keyboard Volume Sync", isOn: $streamer.volumeSyncEnabled)
            .font(.caption)
        
        Divider()
        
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
