import SwiftUI

/// The activity has already been committed when this flow is presented.
struct HikingCompletionFlow: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    let onDone: () -> Void
    @State private var reviewing = true
    @State private var savedReview = false

    var body: some View {
        if reviewing {
            HikingReviewEditorView(session: session, record: record, onClose: { reviewing = false },
                                   onSaved: { savedReview = true; reviewing = false }, justFinished: true)
        } else {
            NavigationStack {
                HikingSavedActivityView(session: session, record: record, onOpenRecording: onDone, onDeleted: onDone, showInitialSaveFeedback: savedReview)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成", action: onDone).accessibilityIdentifier("completed.done")
                        }
                    }
            }
        }
    }
}
