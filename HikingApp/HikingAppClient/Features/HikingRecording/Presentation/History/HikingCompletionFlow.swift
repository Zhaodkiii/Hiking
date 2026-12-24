import SwiftUI

/// The activity has already been committed when this flow is presented.
struct HikingCompletionFlow: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    let onOpenRecording: () -> Void
    let onDone: () -> Void

    private var savedDetail: some View {
        HikingSavedActivityView(session: session, record: record,
                                onOpenRecording: onOpenRecording, onDeleted: onDone)
    }

    var body: some View {
        NavigationStack {
            Group {
                #if DEBUG
                if HikingDebugImport.shared.session?.records.first?.id == record.id {
                    DebugHikeDetail(close: onDone)
                } else {
                    savedDetail
                }
                #else
                savedDetail
                #endif
            }
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("完成", action: onDone).accessibilityIdentifier("completed.done")
                    }
                }
        }
    }
}
