import SwiftUI
import PDFKit

struct PDFKitView: NSViewRepresentable {
    let url: URL
    func makeNSView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displaysPageBreaks = false
        v.backgroundColor = .clear
        v.document = PDFDocument(url: url)
        return v
    }
    func updateNSView(_ v: PDFView, context: Context) {
        if v.document?.documentURL != url { v.document = PDFDocument(url: url) }
    }
}

struct PDFPreviewSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let path: String
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Open in Preview") { Opener.openFile(path) }.buttonStyle(.soft)
                Button("Show in Finder") { Opener.reveal(path) }.buttonStyle(.soft)
                Button("Done") { dismiss() }.buttonStyle(.primary).keyboardShortcut(.defaultAction)
            }
            .padding(16)
            if FileManager.default.fileExists(atPath: path) {
                PDFKitView(url: URL(fileURLWithPath: path))
            } else {
                EmptyState(symbol: "doc.questionmark", title: "File not found", message: path)
            }
        }
        .frame(width: 760, height: 780)
        .background(Theme.card)
        .onExitCommand { dismiss() }
    }
}

struct PreviewTarget: Identifiable { let id = UUID(); let title: String; let path: String }
