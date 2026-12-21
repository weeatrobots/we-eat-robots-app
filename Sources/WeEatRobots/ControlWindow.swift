import AppKit
import WERCore
import SwiftUI

/// Capture's state and the ways out, as the Settings window's Capture section shows
/// them. The capture window this replaced opened by itself when the collector could
/// not be started or another build ran; Settings now opens in its place.
struct CaptureStatusView: View {
    let launcher: CollectorLauncher
    @State private var stopError: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch launcher.state {
            case .checking:
                Label("Looking for the collector…", systemImage: "hourglass")
            case .running(let v, let started):
                Label(started ? "Capture started" : "Capture running", systemImage: "record.circle")
                    .foregroundStyle(.green)
                Text("Collector pid \(String(v.pid)), since \(v.startedAt), build \(String(v.build.prefix(12)))")
                    .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                Text(v.home).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            case .offerReplace(let v):
                Label("Another collector build is running", systemImage: "arrow.triangle.2.circlepath")
                    .foregroundStyle(.orange)
                Text("pid \(String(v.pid)) from \(v.exe), build \(String(v.build.prefix(12))), since \(v.startedAt). "
                     + "This app carries build \(String((launcher.carriedBuild ?? "?").prefix(12))).")
                    .font(.callout).fixedSize(horizontal: false, vertical: true)
                Button("Replace it with this app's collector") { launcher.ensure(replace: v) }
            case .failed(let m):
                Label("Capture is not running", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(m).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                Button("Start capture") { launcher.ensure() }
            }
            if let stopError { Text(stopError).font(.callout).foregroundStyle(.red) }
            HStack {
                Button("Quit app, keep capture") { NSApp.terminate(nil) }
                Button("Stop capture and quit") {
                    if let e = launcher.stopCapture() { stopError = "Could not stop capture: \(e)" } else { NSApp.terminate(nil) }
                }
            }
            .padding(.top, 2)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
