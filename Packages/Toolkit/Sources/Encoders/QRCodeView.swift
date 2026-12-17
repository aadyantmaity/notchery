import Core
import SwiftUI

struct QRCodeView: View {
    @ViewState var input: String
    @ViewState private var code: QRCode?
    @ViewState private var picture: CGImage?
    @ViewState private var problem: String?
    @ViewState private var job = FileJob()

    var body: some View {
        ToolPage("QR code generator") {
            HStack(alignment: .top, spacing: 10) {
                TextBox("Text or link", text: $input, monospaced: false, maxLines: 5)
                if let picture {
                    Image(decorative: picture, scale: 1)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 104, height: 104)
                        .clipShape(.rect(cornerRadius: 8))
                        .accessibilityElement()
                        .accessibilityLabel("QR code preview")
                }
            }
            if code != nil { SaveRow(job, usual: "in Downloads").disabled(job.isRunning) }
            FileJobStatus(job, title: "Saving QR code")
        } footer: {
            if let problem, !input.isEmpty { StatusLine(problem, .failed) } else { StatusLine(code == nil ? "Type text or a link" : "Ready to save") }
            Button("Save SVG") { save(.svg) }.buttonStyle(.notchSecondary).disabled(code == nil || job.isRunning)
            Button("Save PNG") { save(.png) }.buttonStyle(.notchPrimary).disabled(code == nil || job.isRunning)
        }
        .task(id: input) { await update() }
    }

    private func update() async {
        let text = input
        let made = await Task.detached(priority: .userInitiated) {
            let code = Result { () throws(Problem) in try QRCode(text) }
            return (code, (try? code.get())?.image(minimumSide: 208))
        }.value
        guard !Task.isCancelled else { return }
        picture = made.1
        switch made.0 {
        case .success(let new): code = new; problem = nil
        case .failure(let error): code = nil; problem = error.message
        }
    }

    private func save(_ format: QRCode.Format) {
        guard let code else { return }
        job.run { context in
            let folder = try context.folder?.resolved()
                ?? FileManager.default.url(for: .downloadsDirectory, in: .userDomainMask, appropriateFor: nil, create: false)
            return [try await context.write(in: folder, name: "QR code", extension: format.rawValue) { try code.write(format, to: $0) }]
        }
    }
}
