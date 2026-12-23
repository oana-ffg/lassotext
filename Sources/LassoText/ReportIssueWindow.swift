import AppKit
import LassoIssueReporting
import SwiftUI

@MainActor
final class ReportIssueWindow: NSObject, NSWindowDelegate {
    private let form: IssueReportForm
    private var window: NSWindow?
    private var submission: Task<Void, Never>?

    var isOpen: Bool { window?.isOpen ?? false }

    init(appVersion: String, os: String) {
        form = IssueReportForm(appVersion: appVersion, os: os)
    }

    func show(diagnostics: @escaping () -> IssueDiagnostics?) {
        if window == nil {
            let view = ReportIssueView(
                form: form,
                diagnostics: diagnostics,
                send: { [weak self] in self?.send() },
                cancel: { [weak self] in self?.submission?.cancel() },
                close: { [weak self] in self?.window?.close() }
            )
            let window = NSWindow(contentViewController: NSHostingController(rootView: view))
            window.title = "Report Issue"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        submission?.cancel()
        form.dismissSuccess()
    }

    private func send() {
        guard submission == nil else { return }
        submission = Task { [weak self, form] in
            await form.submit()
            self?.submission = nil
        }
    }
}

extension NSWindow {
    /// A minimized window is not visible, but the user is still using it.
    var isOpen: Bool { isVisible || isMiniaturized }
}

private struct ReportIssueView: View {
    private static let issuesURL = URL(string: "https://github.com/oana-ffg/lassotext/issues")!

    @ObservedObject var form: IssueReportForm
    let diagnostics: () -> IssueDiagnostics?
    let send: () -> Void
    let cancel: () -> Void
    let close: () -> Void
    @State private var actionFeedback: String?

    var body: some View {
        VStack {
            if form.submitted {
                VStack(spacing: 16) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.largeTitle).foregroundStyle(.green).accessibilityHidden(true)
                    Text("Report submitted").font(.title2.bold())
                    Button("Done", action: close).keyboardShortcut(.defaultAction)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(alignment: .leading, spacing: 16) {
                    ScrollView {
                        fields.disabled(form.isSubmitting)
                    }
                    Divider()
                    let updates = form.updateDates
                    if !updates.isEmpty {
                        TimelineView(.explicit([Date.now] + updates)) { context in
                            controls(at: context.date)
                        }
                    } else {
                        controls(at: .now)
                    }
                }
                .padding(24)
            }
        }
        .frame(width: 560, height: 565)
        .onChange(of: form.draft) { _, _ in actionFeedback = nil }
        .onChange(of: form.isSubmitting) { _, _ in actionFeedback = nil }
    }

    private var fields: some View {
        VStack(alignment: .leading, spacing: 15) {
            input("Summary (optional)") {
                TextField("Summary", text: $form.draft.summary, prompt: Text("Short title"))
                    .labelsHidden()
            }
            input("Description (required)") {
                TextEditor(text: $form.draft.message)
                    .font(.body)
                    .frame(minHeight: 125)
                    .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.quaternary))
                    .accessibilityLabel("Description (required)")
            }
            input("Reply email (optional)") {
                TextField("Reply email", text: $form.draft.replyTo)
                    .labelsHidden()
                    .textContentType(.emailAddress)
            }
            Text(form.versionDisclosure)
                .font(.callout)
                .foregroundStyle(.secondary)
            Toggle("Include diagnostic logs", isOn: Binding(
                get: { form.draft.diagnostics != nil },
                set: { enabled in form.draft.setDiagnostics(enabled ? diagnostics() : nil) }
            ))
            if let preview = form.draft.diagnostics {
                input("Diagnostics preview") {
                    Text(verbatim: preview)
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(8)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 4))
                }
            }
        }
        .padding(2)
    }

    private func input<Content: View>(_ label: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(label).font(.subheadline.weight(.medium))
            content()
        }
    }

    private func controls(at date: Date) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let failure = form.failureMessage(at: date)
            if let failure {
                Text(failure).foregroundStyle(.red)
            }
            if let until = form.waitUntil(at: date) {
                Text("Sending available at \(until.formatted(date: .abbreviated, time: .standard)).")
                    .foregroundStyle(.secondary)
            }
            if failure != nil {
                HStack {
                    Button("Copy Report") { copy(form.copyText(), feedback: "Report copied.") }
                        .disabled(!form.canCopyReport)
                    if let preview = form.draft.diagnostics {
                        Button("Copy Diagnostics") { copy(preview, feedback: "Diagnostics copied.") }
                    }
                    Button("Open Public GitHub Issues") {
                        if !NSWorkspace.shared.open(Self.issuesURL) {
                            actionFeedback = "Couldn’t open GitHub Issues in your browser."
                        }
                    }
                }
            }
            if let actionFeedback {
                Text(actionFeedback).foregroundStyle(.secondary)
            }
            HStack {
                Spacer()
                if form.isSubmitting {
                    ProgressView().controlSize(.small)
                    Text("Submitting…").foregroundStyle(.secondary)
                    Button("Cancel", action: cancel)
                } else if form.canStartSeparateReport(at: date) {
                    Button("Start Separate Report") { form.startSeparateReport() }
                } else {
                    Button(form.submitLabel, action: send)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!form.canSubmit(at: date))
                }
            }
        }
        .font(.callout)
    }

    private func copy(_ text: String, feedback: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        actionFeedback = pasteboard.setString(text, forType: .string) ? feedback : "Couldn’t copy to the clipboard."
    }
}
