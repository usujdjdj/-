#if os(iOS)
import SwiftUI

struct ConversationHistory: View {
    @ObservedObject var model: Interpreter
    @State private var search = ""
    @State private var pendingDeletion: String?
    @State private var showingDeleteConfirmation = false

    private var results: [SavedConversation] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return model.history }
        return model.history.filter { conversation in
            conversation.lines.contains {
                $0.original.localizedStandardContains(query) || $0.translated.localizedStandardContains(query)
            }
        }
    }

    var body: some View {
        Group {
            if model.history.isEmpty {
                ScrollView {
                    historyEmpty
                        .frame(maxWidth: 580)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                }
                .background(InterpreterPalette.paper.ignoresSafeArea())
            } else {
                historyList
                    .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always),
                                prompt: "搜索原文或译文")
            }
        }
        .navigationTitle("历史记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .confirmationDialog("删除这场同传记录？", isPresented: $showingDeleteConfirmation,
                            titleVisibility: .visible, presenting: pendingDeletion) { id in
            Button("删除记录", role: .destructive) {
                guard let index = model.history.firstIndex(where: { $0.id == id }) else { return }
                model.deleteHistory(IndexSet(integer: index))
            }
            Button("取消", role: .cancel) { }
        } message: { _ in
            Text("这场记录中的定稿字幕会从 iPhone 移除。")
        }
    }

    private var historyList: some View {
        List {
            if model.historyError {
                Section {
                    Button {
                        model.retryHistoryAccess()
                    } label: {
                        Label("历史记录操作失败，点此重试", systemImage: "exclamationmark.circle")
                            .foregroundStyle(InterpreterPalette.warning)
                    }
                }
            }
            Section {
                if results.isEmpty {
                    VStack(alignment: .leading, spacing: 9) {
                        Text("没有找到匹配的字幕").font(.headline)
                        Text("试试更短的关键词，或换用另一种语言搜索。")
                            .font(.subheadline).foregroundStyle(InterpreterPalette.muted)
                        Button("清除搜索") { search = "" }
                            .font(.subheadline.weight(.semibold))
                    }
                    .padding(.vertical, 12)
                }
                ForEach(results) { conversation in
                    NavigationLink {
                        ConversationDetail(model: model, id: conversation.id)
                    } label: {
                        ConversationListRow(conversation: conversation)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button {
                            confirmDeletion(conversation.id)
                        } label: {
                            Label("删除", systemImage: "trash")
                        }
                        .tint(.red)
                    }
                    .accessibilityAction(named: Text("删除记录")) {
                        confirmDeletion(conversation.id)
                    }
                }
            } footer: {
                Text("记录仅保存在这台 iPhone。向左轻扫记录可删除。")
            }
        }
        .scrollDismissesKeyboard(.interactively)
    }

    private func confirmDeletion(_ id: String) {
        pendingDeletion = id
        showingDeleteConfirmation = true
    }

    @ViewBuilder
    private var historyEmpty: some View {
        if model.historyError {
            PhoneStateCard(icon: "exclamationmark.circle", title: "历史记录暂时不可用",
                           message: "请解锁 iPhone 并检查可用空间。") {
                Button("重新读取") { model.retryHistoryAccess() }.buttonStyle(.borderedProminent)
            }
        } else if !model.historyLoaded {
            PhoneStateCard(icon: "clock", title: "正在读取历史记录", message: "字幕记录保存在本机。") {
                ProgressView().accessibilityLabel("正在读取历史记录")
            }
        } else {
            PhoneStateCard(icon: "clock", title: "还没有同传记录",
                           message: "从手表开始一场同传。生成的定稿字幕会自动保存在这里。")
        }
    }
}

private struct ConversationListRow: View {
    let conversation: SavedConversation

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(conversation.lines.first?.translated.isEmpty == false
                 ? conversation.lines.first?.translated ?? interfaceText("同传记录")
                 : conversation.lines.first?.original ?? interfaceText("同传记录"))
                .font(.body.weight(.semibold))
                .foregroundStyle(InterpreterPalette.ink)
                .lineLimit(2)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { date; count }
                VStack(alignment: .leading, spacing: 3) { date; count }
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }

    private var date: some View {
        Text(conversation.startedAt.formatted(date: .abbreviated, time: .shortened))
            .font(.caption).foregroundStyle(InterpreterPalette.muted)
    }

    private var count: some View {
        Text(interfaceFormat("%lld 条字幕", Int64(conversation.lines.count)))
            .font(.caption).foregroundStyle(InterpreterPalette.muted)
    }
}

struct ConversationDetail: View {
    @ObservedObject var model: Interpreter
    let id: String

    private var conversation: SavedConversation? { model.history.first { $0.id == id } }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 13) {
                if let conversation, !conversation.lines.isEmpty {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(conversation.startedAt.formatted(date: .long, time: .omitted))
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(InterpreterPalette.ink)
                            .accessibilityAddTraits(.isHeader)
                        Text(interfaceFormat("%@ · %lld 条字幕", conversation.startedAt.formatted(date: .omitted, time: .shortened),
                                             Int64(conversation.lines.count)))
                            .font(.subheadline)
                            .foregroundStyle(InterpreterPalette.muted)
                    }
                    .padding(.bottom, 5)
                    ForEach(conversation.lines) { caption in
                        PhoneTranscriptRow(caption: caption)
                    }
                } else {
                    PhoneStateCard(icon: "text.bubble", title: "没有可显示的字幕",
                                   message: "这场同传没有保存字幕，或记录已被移除。")
                }
            }
            .frame(maxWidth: 608, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .background(InterpreterPalette.paper.ignoresSafeArea())
        .navigationTitle("同传记录")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        .toolbar {
            if let conversation, !conversation.lines.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    ShareLink(item: conversation.lines.map(\.shareText).joined(separator: "\n\n")) {
                        Label("分享记录", systemImage: "square.and.arrow.up")
                    }
                    .accessibilityIdentifier("share-transcript")
                }
            }
        }
    }
}
#endif
