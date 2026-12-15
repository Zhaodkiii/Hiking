import SwiftUI

/// The activity has already been committed when this flow is presented.
struct HikingCompletionFlow: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    let onOpenRecording: () -> Void
    let onDone: () -> Void

    var body: some View {
        NavigationStack {
            HikingSavedActivityView(session: session, record: record,
                                    onOpenRecording: onOpenRecording, onDeleted: onDone)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成", action: onDone).accessibilityIdentifier("completed.done")
                    }
                }
        }
    }
}
