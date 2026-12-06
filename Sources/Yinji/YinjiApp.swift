import AppKit
import AVFoundation
import SwiftUI

@main
struct YinjiApp: App {
    var body: some Scene {
        Window("音记", id: "library") {
            LibraryView().frame(minWidth: 780, minHeight: 510)
        }.defaultSize(width: 1020, height: 680)
        Settings { AgentSettings() }
    }
}

struct LibraryView: View {
    @AppStorage("sourcePath") private var path = ""
    @State private var refreshID = UUID()
    @State private var recordings: [Recording] = []
    @State private var selected: Recording.ID?
    @State private var query = ""
    @State private var watchOnly = false
    @State private var issue: String?
    @State private var loading = false

    private var isVoiceMemos: Bool { path == Library.voiceMemos.path }
    private var sourceName: String { isVoiceMemos ? "语音备忘录" : URL(filePath: path).lastPathComponent }
    private var filtered: [Recording] {
        recordings.filter {
            (!watchOnly || $0.isFromWatch) && (query.isEmpty || $0.title.localizedCaseInsensitiveContains(query))
        }
    }

    var body: some View {
        NavigationSplitView {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.circle.fill").font(.system(size: 30)).foregroundStyle(Color.accentColor)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("音记").font(.title3.bold())
                        Text(path.isEmpty ? "录音资料库" : sourceName).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Menu {
                        Button("连接语音备忘录", systemImage: "waveform") { choose(Library.voiceMemos) }
                        Button("选择录音文件夹…", systemImage: "folder") { pickFolder() }
                        if !path.isEmpty { Button("刷新列表", systemImage: "arrow.clockwise") { refreshID = UUID() } }
                    } label: { Image(systemName: "ellipsis.circle") }
                    .menuStyle(.borderlessButton).fixedSize().accessibilityLabel("录音来源")
                }.padding(16)
                Divider()
                if isVoiceMemos && issue == nil {
                    VStack(spacing: 3) {
                        collectionButton("所有录音", icon: "waveform", count: recordings.count, watch: false)
                        collectionButton("Apple Watch 录音", icon: "applewatch", count: recordings.filter(\.isFromWatch).count, watch: true)
                    }.padding(8)
                    Divider()
                }
                List(selection: $selected) {
                    ForEach(filtered) { item in
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(item.title).lineLimit(2).fontWeight(.medium)
                                if item.url == nil {
                                    Image(systemName: "icloud").foregroundStyle(.secondary)
                                        .accessibilityLabel("音频尚未就绪")
                                }
                            }
                            Text(item.date.formatted(date: .abbreviated, time: .shortened))
                                .font(.caption).foregroundStyle(.secondary)
                        }.padding(.vertical, 4).tag(item.id)
                    }
                }
                .searchable(text: $query, placement: .sidebar, prompt: "搜索录音")
                Divider()
                Label("\(filtered.count) 条录音", systemImage: "waveform")
                    .font(.caption).foregroundStyle(.secondary).padding(12)
            }.navigationSplitViewColumnWidth(min: 220, ideal: 265, max: 350)
        } detail: {
            if let issue {
                ContentUnavailableView {
                    Label("无法读取录音来源", systemImage: "folder.badge.questionmark")
                } description: { Text(issue).frame(maxWidth: 460) } actions: {
                    Button("重试") { refreshID = UUID() }
                    Button("选择文件夹…") { pickFolder() }
                }
            } else if let item = filtered.first(where: { $0.id == selected }) {
                if item.url != nil {
                    RecordingView(recording: item).id(item.revision)
                } else {
                    ContentUnavailableView {
                        Label(item.title, systemImage: "icloud")
                    } description: {
                        Text("本机尚无可读取的音频。请在语音备忘录中打开这条录音，下载完成后音记会自动刷新。")
                    }
                }
            } else if !recordings.isEmpty && filtered.isEmpty {
                ContentUnavailableView(query.isEmpty ? "没有 Apple Watch 录音" : "没有匹配的录音",
                                       systemImage: query.isEmpty ? "applewatch" : "magnifyingglass")
            } else if loading && recordings.isEmpty {
                ProgressView("读取录音列表…")
            } else {
                ContentUnavailableView {
                    Label(path.isEmpty ? "连接你的录音" : (recordings.isEmpty ? "等待录音" : "选择一条录音"),
                          systemImage: "waveform")
                } description: {
                    Text(path.isEmpty ? "从 Mac 的语音备忘录或录音文件夹开始。" :
                            (recordings.isEmpty ? "此来源新增的音频文件会自动出现在这里。" : "在侧栏选择录音，播放或生成摘要。"))
                } actions: {
                    if path.isEmpty {
                        Button("连接语音备忘录") { choose(Library.voiceMemos) }.buttonStyle(.borderedProminent)
                        Button("选择文件夹…") { pickFolder() }
                    }
                }
            }
        }
        .onChange(of: filtered.map(\.id)) { _, ids in
            if selected.map(ids.contains) != true { selected = ids.first }
        }
        .task(id: refreshID) {
            guard !path.isEmpty else { return }
            loading = true
            let url = URL(filePath: path)
            let memo = isVoiceMemos
            while !Task.isCancelled {
                do {
                    let next = try await Task.detached(priority: .utility) { try Library.scan(url, voiceMemos: memo) }.value
                    try Task.checkCancellation()
                    issue = nil
                    recordings = next
                    loading = false
                    try await Task.sleep(for: .seconds(4))
                } catch {
                    if Task.isCancelled { return }
                    recordings = []
                    selected = nil
                    loading = false
                    issue = memo ? "macOS 未允许读取语音备忘录，或本机尚无录音库。请在系统设置的「隐私与安全性」中检查音记的访问权限后重试。也可以把录音拖到 Finder 文件夹，再选择该文件夹。\n\n\(error.localizedDescription)" : error.localizedDescription
                    return
                }
            }
        }
    }

    private func collectionButton(_ title: String, icon: String, count: Int, watch: Bool) -> some View {
        Button {
            watchOnly = watch
        } label: {
            HStack(spacing: 9) {
                Image(systemName: icon).frame(width: 20)
                Text(title)
                Spacer()
                Text(count.formatted()).monospacedDigit().foregroundStyle(.secondary)
            }
            .padding(.horizontal, 9).padding(.vertical, 6)
            .background(watchOnly == watch ? Color.accentColor.opacity(0.13) : .clear,
                        in: RoundedRectangle(cornerRadius: 6))
            .contentShape(Rectangle())
        }.buttonStyle(.plain)
            .accessibilityLabel(title).accessibilityValue("\(count) 条")
            .accessibilityAddTraits(watchOnly == watch ? [.isSelected] : [])
    }

    private func choose(_ url: URL) {
        path = url.standardizedFileURL.path
        query = ""
        watchOnly = false
        issue = nil
        selected = nil
        recordings = []
        refreshID = UUID()
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "使用此文件夹"
        if panel.runModal() == .OK, let url = panel.url { choose(url) }
    }
}

private struct RecordingView: View {
    let recording: Recording
    @AppStorage("agent") private var agent = Agent.agy
    @AppStorage("language") private var language = "zh-CN"
    @State private var result = ""
    @State private var transcript = ""
    @State private var showTranscript = false
    @State private var message: String?
    @State private var stage = ""
    @State private var job: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Text(recording.date.formatted(date: .long, time: .shortened)).foregroundStyle(.secondary).font(.callout)
                Text(recording.title).font(.system(size: 30, weight: .semibold)).lineLimit(2).textSelection(.enabled)
            }
            if let url = recording.url { AudioPlayerView(url: url) }
            Divider()
            HStack {
                Text("AI 摘要").font(.title3.bold())
                Spacer()
                Picker("Agent CLI", selection: $agent) {
                    ForEach(Agent.allCases) { Text($0.name).tag($0) }
                }.fixedSize().labelsHidden().disabled(job != nil)
                if job != nil { Button("取消") { job?.cancel() } }
                else {
                    Button(result.isEmpty ? "生成摘要" : "重新生成", systemImage: "sparkles") { start() }
                        .buttonStyle(.borderedProminent)
                }
            }
            if agent != .agy {
                Picker("录音语言", selection: $language) {
                    Text("普通话").tag("zh-CN")
                    Text("English").tag("en-US")
                }.fixedSize().disabled(job != nil)
            }
            Text(agent == .agy ? "agy 会将原始音频交给所选模型处理。" : "先在 Mac 上转写，再将文字交给 \(agent.name)。")
                .font(.caption).foregroundStyle(.secondary)
            if job != nil { HStack { ProgressView().controlSize(.small); Text(stage) }.font(.callout) }
            if let message {
                VStack(alignment: .leading, spacing: 6) {
                    Text(message).foregroundStyle(.red).textSelection(.enabled).lineLimit(5)
                    SettingsLink { Text("CLI 设置…") }
                }.font(.callout)
            }
            if !transcript.isEmpty {
                Picker("显示内容", selection: $showTranscript) {
                    Text("摘要").tag(false)
                    Text("本机转写稿").tag(true)
                }.pickerStyle(.segmented).fixedSize()
            }
            ScrollView {
                Text(showTranscript ? transcript : (result.isEmpty ? "暂无摘要" : result))
                    .foregroundStyle(!showTranscript && result.isEmpty ? .secondary : .primary)
                    .frame(maxWidth: .infinity, alignment: .leading).lineSpacing(5).textSelection(.enabled)
            }.frame(maxHeight: .infinity, alignment: .top)
        }
        .padding(30)
        .onAppear { load() }
        .onChange(of: agent) { load() }
        .onChange(of: language) { load() }
        .onDisappear { job?.cancel() }
    }

    private func load() {
        message = nil
        showTranscript = false
        guard let folder = try? Notes.directory(for: recording) else { result = ""; transcript = ""; return }
        result = (try? String(contentsOf: folder.appending(path: Notes.resultName(agent, language)), encoding: .utf8)) ?? ""
        transcript = (try? String(contentsOf: folder.appending(path: "transcript-\(language).txt"), encoding: .utf8)) ?? ""
    }

    private func start() {
        guard let executable = agent.executable else {
            message = "找不到 \(agent.rawValue)。请先安装并登录，或在设置中选择 CLI 可执行文件。"
            return
        }
        message = nil
        stage = "正在准备…"
        job = Task {
            defer { job = nil }
            do {
                result = try await Notes.summarize(recording: recording, agent: agent, executable: executable, language: language,
                                                   model: UserDefaults.standard.string(forKey: "model.\(agent.rawValue)") ?? "") { label in
                    await MainActor.run { stage = label }
                }
                load()
            } catch {
                load()
                if !Task.isCancelled { message = error.localizedDescription }
            }
        }
    }
}

private struct AudioPlayerView: View {
    let url: URL
    @State private var player: AVAudioPlayer?
    @State private var playing = false
    @State private var position = 0.0
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading) {
            HStack(spacing: 14) {
                Button {
                    guard let player else { return }
                    if playing { player.pause(); playing = false }
                    else {
                        if position >= player.duration { player.currentTime = 0 }
                        playing = player.play()
                    }
                } label: {
                    Image(systemName: playing ? "pause.circle.fill" : "play.circle.fill").font(.system(size: 32))
                }.buttonStyle(.plain).foregroundStyle(Color.accentColor).disabled(player == nil)
                    .accessibilityLabel(playing ? "暂停" : "播放")
                Text(clock(position)).monospacedDigit().font(.caption)
                Slider(value: Binding(get: { position }, set: { position = $0; player?.currentTime = $0 }),
                       in: 0...max(player?.duration ?? 0, 0.01)).accessibilityLabel("播放位置").disabled(player == nil)
                Text(clock(player?.duration ?? 0)).monospacedDigit().font(.caption)
            }
            if let problem { Text(problem).font(.caption).foregroundStyle(.secondary) }
        }.padding(14).background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
        .task(id: url) {
            do {
                player?.stop()
                player = try AVAudioPlayer(contentsOf: url)
                position = 0
                playing = false
                problem = nil
                while !Task.isCancelled {
                    if playing, let player {
                        if player.isPlaying { position = player.currentTime }
                        else { position = player.duration; playing = false }
                    }
                    try await Task.sleep(for: .milliseconds(250))
                }
            } catch {
                if !Task.isCancelled { player = nil; problem = "无法播放此音频：\(error.localizedDescription)" }
            }
        }.onDisappear { player?.stop() }
    }

    private func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct AgentSettings: View {
    @State private var version = 0
    var body: some View {
        Form {
            ForEach(Agent.allCases) { agent in
                LabeledContent(agent.name) {
                    VStack(alignment: .trailing, spacing: 5) {
                        Text(agent.executable?.path ?? "未找到").font(.caption).textSelection(.enabled)
                        ModelField(agent: agent)
                        HStack {
                            Button("自动查找") {
                                UserDefaults.standard.removeObject(forKey: agent.pathKey)
                                version += 1
                            }
                            Button("选择程序…") {
                                let panel = NSOpenPanel()
                                panel.showsHiddenFiles = true
                                if panel.runModal() == .OK, let url = panel.url {
                                    UserDefaults.standard.set(url.path, forKey: agent.pathKey)
                                    version += 1
                                }
                            }
                        }
                    }
                }
            }
        }.formStyle(.grouped).frame(width: 530).fixedSize(horizontal: false, vertical: true).id(version)
    }
}

private struct ModelField: View {
    @AppStorage private var model: String
    init(agent: Agent) { _model = AppStorage(wrappedValue: "", "model.\(agent.rawValue)") }
    var body: some View {
        TextField("模型（留空使用 CLI 默认值）", text: $model)
            .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
    }
}
