import SwiftUI

/// The activity has already been committed when this flow is presented.
struct HikingCompletionFlow: View {
    @ObservedObject var session: HikingRecordingSession
    let record: HikingSavedRecord
    let onDone: () -> Void
    @State private var reviewing = true

    var body: some View {
        if reviewing {
            HikingReviewEditorView(session: session, record: record, onClose: { reviewing = false },
                                   onSaved: { reviewing = false })
        } else {
            NavigationStack {
                HikingSavedActivityView(session: session, record: record, onDeleted: onDone)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("完成", action: onDone).accessibilityIdentifier("completed.done")
                        }
                    }
            }
        }
    }
}
