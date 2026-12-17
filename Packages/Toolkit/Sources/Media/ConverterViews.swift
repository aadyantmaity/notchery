import Core
import SwiftUI

/// The files for a tool, with a button to select other files.
private struct ChosenFiles: View {
    let files: [URL]
    let detail: String
    let isBusy: Bool
    let change: () -> Void

    var body: some View {
        FileRow(
            name: files.count == 1 ? files[0].lastPathComponent : "\(files.count) files", detail: detail,
            state: .waiting, actionTitle: "Change", action: change
        )
        .disabled(isBusy)
    }
}

struct VideoConverterView: View {
    @ViewState var files: [URL]
    @ViewState private var settings = VideoSettings()
    @ViewState private var facts: MediaFacts?
    @ViewState private var problem: String?
    @ViewState private var losses: String?
    @ViewState private var job = FileJob()

    var body: some View {
        ToolPage("Video converter") {
            if files.isEmpty {
                FileDropArea("Drop videos here", types: MediaFiles.videoTypes) { files = $0 }
            } else {
                ChosenFiles(files: files, detail: detail, isBusy: job.isRunning) { files = []; job.reset() }
                HStack(spacing: 8) {
                    SegmentedChoice("File type", selection: $settings.container, options: VideoContainer.allCases.map { ($0, $0.title) })
                    SegmentedChoice("Codec", selection: $settings.codec, options: VideoCodec.allCases.map { ($0, $0.title) })
                }
                .disabled(job.isRunning)
                SaveRow(job, originals: files).disabled(job.isRunning)
                FileJobStatus(job, title: files.count == 1 ? "Converting video" : "Converting \(files.count) videos")
            }
        } footer: {
            footer
        }
        .task(id: files) { await load() }
        .onChange(of: settings) { job.reset(); losses = nil }
    }

    @ViewBuilder private var footer: some View {
        if files.isEmpty {
            StatusLine("To MP4 or MOV")
        } else {
            if let problem { StatusLine(problem, .failed) } else { StatusLine(note) }
            Button("Convert", action: convert).buttonStyle(.notchPrimary).disabled(job.isRunning || problem != nil)
        }
    }

    private var detail: String {
        guard let facts, files.count == 1 else { return files.count == 1 ? "Video" : "Videos" }
        let rate = facts.frameRate.formatted(.number.precision(.fractionLength(0...2)))
        return "\(MediaTime.clock(Int(facts.duration))), \(Int(facts.size.width))×\(Int(facts.size.height)), \(rate) fps\(facts.isHDR ? ", HDR" : "")"
    }

    private var note: String {
        if case .finished = job.state, let losses { return losses }
        guard let facts else { return "The originals stay as they are" }
        let expected = VideoConverter.expectedLosses(facts, settings)
        if !expected.isEmpty { return expected.joined(separator: " ") }
        return VideoConverter.copiesVideo(facts, settings) ? "" : "The original stays as it is"
    }

    private func load() async {
        facts = nil
        problem = nil
        losses = nil
        guard files.count == 1 else { return }
        do {
            let loaded = try await MediaFacts.load(files[0])
            guard !Task.isCancelled else { return }
            facts = loaded
            if !loaded.hasVideo { problem = "This file has no video in it." }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func convert() {
        let (files, settings) = (files, settings)
        losses = nil
        job.run { context in
            try await context.each(files) { file, context in
                let before = try await MediaFacts.load(file)
                let made = try await VideoConverter.convert(file, settings, context: context)
                let lost = VideoConverter.losses(from: before, to: try await MediaFacts.load(made))
                if !lost.isEmpty { await report(lost, in: files.count == 1 ? nil : file.lastPathComponent) }
                return made
            }
        }
    }

    private func report(_ lost: [String], in name: String?) {
        let text = (name.map { "\($0): " } ?? "Lost or changed: ") + lost.joined(separator: ", ")
        losses = [losses, text].compactMap(\.self).joined(separator: ". ")
    }
}

struct MP3View: View {
    @ViewState var files: [URL]
    @ViewState private var kilobits = 192
    @ViewState private var duration: Double?
    @ViewState private var problem: String?
    @ViewState private var job = FileJob()

    var body: some View {
        ToolPage("MP4 to MP3") {
            if files.isEmpty {
                FileDropArea("Drop videos or sound here", types: MediaFiles.allTypes) { files = $0 }
            } else {
                ChosenFiles(files: files, detail: detail, isBusy: job.isRunning) { files = []; job.reset() }
                HStack(spacing: 8) {
                    Text("Quality").font(Style.caption).foregroundStyle(Style.textSecondary).padding(.leading, 6)
                    SegmentedChoice("Kilobits per second", selection: $kilobits, options: MP3Converter.bitrates.map { ($0, "\($0)") })
                    Text("kbps").font(Style.caption).foregroundStyle(Style.textSecondary)
                }
                .disabled(job.isRunning)
                SaveRow(job, originals: files).disabled(job.isRunning)
                FileJobStatus(job, title: files.count == 1 ? "Making MP3" : "Making \(files.count) MP3s")
            }
        } footer: {
            if files.isEmpty {
                StatusLine("Any video or sound macOS can read")
            } else {
                if let problem { StatusLine(problem, .failed) } else { StatusLine("The original stays as it is") }
                Button("Make MP3", action: convert).buttonStyle(.notchPrimary).disabled(job.isRunning || problem != nil)
            }
        }
        .task(id: files) { await load() }
        .onChange(of: kilobits) { job.reset() }
    }

    private var detail: String {
        guard let duration, files.count == 1 else { return files.count == 1 ? "Sound" : "Videos or sound" }
        let size = Int64(duration * Double(kilobits) * 125)
        return "\(MediaTime.clock(Int(duration))), about \(size.formatted(.byteCount(style: .file))) as MP3"
    }

    private func load() async {
        duration = nil
        problem = nil
        guard files.count == 1 else { return }
        do {
            let facts = try await MediaFacts.load(files[0])
            guard !Task.isCancelled else { return }
            duration = facts.duration
            if !facts.hasAudio { problem = "There is no sound in this file, so there is nothing to make an MP3 from." }
        } catch {
            if !Task.isCancelled { problem = error.localizedDescription }
        }
    }

    private func convert() {
        let (files, kilobits) = (files, kilobits)
        job.run { context in
            try await context.each(files) { try await MP3Converter.convert($0, kilobits: kilobits, context: $1) }
        }
    }
}
