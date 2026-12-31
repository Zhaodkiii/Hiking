import SwiftUI

/// The activity has already been committed when this flow is presented.
struct HikingCompletionFlow: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    let onOpenRecording: () -> Void
    let onDone: () -> Void
    var finishIssue: String? = nil

    private var savedDetail: some View {
        HikingSavedActivityView(session: session, record: record,
                                onOpenRecording: onOpenRecording, onDeleted: onDone, autoReplay: true, finishIssue: finishIssue)
    }

    var body: some View {
        NavigationStack {
            savedDetail
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.ui("完成"), action: onDone).accessibilityIdentifier("completed.done")
                    }
                }
        }
    }
}
