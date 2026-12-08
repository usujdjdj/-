#if os(iOS)
import SwiftUI
import UIKit

final class TranscriptTypographyStore: ObservableObject {
    @Published private(set) var book = TranscriptTypographyBook()
    @Published private(set) var storageError = false
    private let defaults = UserDefaults.standard

    init() { reload() }

    func reload() {
        do {
            book = try TranscriptTypographyBook.load(from: defaults)
            storageError = false
        } catch { storageError = true }
    }

    @discardableResult
    func update(_ change: (inout TranscriptTypographyBook) throws -> Void) rethrows -> Bool {
        var updated = book
        try change(&updated)
        guard updated != book else { return !storageError }
        do {
            try updated.write(to: defaults)
            book = updated
            storageError = false
            return true
        } catch {
            storageError = true
            return false
        }
    }
}

struct TranscriptParagraph: UIViewRepresentable {
    let text: String
    let typography: TranscriptTypography
    var sizeScale: Double = 1
    var color = UIColor.label
    var weight: UIFont.Weight = .regular
    var maxLines = 0
    var selectable = true
    @Environment(\.dynamicTypeSize) private var dynamicType
    @Environment(\.colorScheme) private var colorScheme

    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false
        view.isScrollEnabled = false
        view.backgroundColor = .clear
        view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return view
    }

    func updateUIView(_ view: UITextView, context: Context) {
        let format = typography.bounded
        let font = UIFontMetrics(forTextStyle: .body).scaledFont(
            for: .systemFont(ofSize: CGFloat(format.fontSize * sizeScale), weight: weight),
            compatibleWith: UITraitCollection(preferredContentSizeCategory: dynamicType.uiCategory))
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = switch format.alignment {
        case .leading: .left
        case .centered: .center
        case .justified: .justified
        }
        paragraph.baseWritingDirection = .leftToRight
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.minimumLineHeight = font.lineHeight * CGFloat(format.lineHeight)
        paragraph.maximumLineHeight = paragraph.minimumLineHeight
        paragraph.paragraphSpacing = CGFloat(format.paragraphSpacing)
        let foreground = color.resolvedColor(with: UITraitCollection(userInterfaceStyle: colorScheme == .dark ? .dark : .light))
        let value = NSAttributedString(string: text, attributes: [
            .font: font, .foregroundColor: foreground, .paragraphStyle: paragraph, .kern: format.tracking
        ])
        view.isSelectable = selectable
        view.textContainer.maximumNumberOfLines = maxLines
        view.textContainer.lineBreakMode = maxLines > 0 ? .byTruncatingTail : .byWordWrapping
        if !value.isEqual(to: view.attributedText ?? NSAttributedString(string: "")) { view.attributedText = value }
        view.invalidateIntrinsicContentSize()
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(fitted.height))
    }
}

private extension DynamicTypeSize {
    var uiCategory: UIContentSizeCategory {
        switch self {
        case .xSmall: .extraSmall
        case .small: .small
        case .medium: .medium
        case .large: .large
        case .xLarge: .extraLarge
        case .xxLarge: .extraExtraLarge
        case .xxxLarge: .extraExtraExtraLarge
        case .accessibility1: .accessibilityMedium
        case .accessibility2: .accessibilityLarge
        case .accessibility3: .accessibilityExtraLarge
        case .accessibility4: .accessibilityExtraExtraLarge
        case .accessibility5: .accessibilityExtraExtraExtraLarge
        @unknown default: .large
        }
    }
}

struct PhoneTypographySettings: View {
    @EnvironmentObject private var styles: TranscriptTypographyStore
    @Environment(\.displayScale) private var displayScale
    var captions: [Caption]
    @State private var name = ""
    @State private var feedback = ""
    @State private var showingDelete = false
    @State private var expanded = false
    @FocusState private var enteringName: Bool

    private var activeTemplate: TranscriptTemplate? {
        styles.book.templates.first { $0.id == styles.book.selectedID }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                templatePanel
                formatPanel
                if styles.storageError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("无法读写排版设置").font(.headline)
                        Button("重试") { styles.reload() }.buttonStyle(.bordered)
                    }
                    .accessibilityIdentifier("typography-storage-error")
                }
            }
            .padding(16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .top, spacing: 0) { previewPanel }
        .scrollDismissesKeyboard(.interactively)
        .background(InterpreterPalette.paper.ignoresSafeArea())
        .navigationTitle("字幕排版")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("删除这个模板？", isPresented: $showingDelete,
                            titleVisibility: .visible, presenting: activeTemplate) { template in
            Button("删除模板", role: .destructive) {
                if styles.update({ $0.remove(template.id) }) { feedback = interfaceText("模板已删除") }
            }
            Button("取消", role: .cancel) {}
        }
    }

    private var templatePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("排版模板").font(.headline)
            Menu {
                Button("恢复默认排版") {
                    if styles.update({ $0.useDefault() }) { feedback = interfaceText("已恢复默认排版") }
                }
                ForEach(styles.book.templates) { template in
                    Button {
                        if styles.update({ $0.select(template.id) }) { feedback = interfaceText("模板已应用") }
                    } label: {
                        if template.id == styles.book.selectedID {
                            Label(template.name, systemImage: "checkmark")
                        } else { Text(template.name) }
                    }
                }
            } label: {
                HStack(spacing: 8) {
                    Text(activeTemplate?.name ?? interfaceText(styles.book.current == .defaults ? "默认排版" : "当前排版"))
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down")
                }
            }
            .buttonStyle(.bordered)
            .accessibilityIdentifier("typography-template-picker")
            if styles.book.templates.isEmpty {
                Text("还没有保存的模板。").font(.footnote).foregroundStyle(.secondary)
            }
            TextField("模板名称", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($enteringName)
                .submitLabel(.done)
                .onSubmit(save)
                .accessibilityIdentifier("typography-template-name")
            VStack(alignment: .leading, spacing: 8) {
                Button("保存为模板", action: save)
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("typography-save")
                if activeTemplate != nil {
                    Button("删除模板", role: .destructive) { showingDelete = true }
                        .buttonStyle(.bordered)
                        .accessibilityIdentifier("typography-delete")
                }
            }
            if !feedback.isEmpty {
                Text(feedback).font(.footnote).foregroundStyle(.primary)
                    .accessibilityIdentifier("typography-feedback")
            }
        }
        .padding(16)
        .background(panel)
    }

    private var formatPanel: some View {
        VStack(alignment: .leading, spacing: 16) {
            control("字体大小", id: "font", field: \.fontSize, range: 14...32, step: 1, digits: 0)
            control("行高", id: "line-height", field: \.lineHeight, range: 1.5...1.7, step: 0.05, digits: 2)
            control("段间距", id: "paragraph", field: \.paragraphSpacing, range: 0...32, step: 4, digits: 0)
            control("页边距", id: "margin", field: \.margin, range: 8...32, step: 4, digits: 0)
            control("字间距", id: "tracking", field: \.tracking, range: 0...3, step: 0.25, digits: 2)
            Picker("对齐方式", selection: binding(\.alignment)) {
                ForEach(TranscriptAlignment.allCases) { option in
                    Text(interfaceText(option.title)).tag(option)
                }
            }
            .accessibilityIdentifier("typography-alignment")
        }
        .padding(16)
        .background(panel)
    }

    private var previewPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("实时预览").font(.headline).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button(interfaceText(expanded ? "收起" : "查看全文")) { expanded.toggle() }
                    .font(.subheadline)
                    .accessibilityIdentifier("typography-preview-expand")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: CGFloat(styles.book.current.paragraphSpacing)) {
                    previewText(interfaceText("字幕阅读"), scale: 1.18, weight: .semibold)
                    if let latest = captions.last {
                        previewText(latest.translated.isEmpty ? latest.original : latest.translated, lines: expanded ? 0 : 4)
                        if !latest.translated.isEmpty { previewText(latest.original, lines: expanded ? 0 : 4) }
                    } else {
                        previewText(interfaceText("说话时，原文和译文会在同一组字幕里更新。"), lines: expanded ? 0 : 4)
                    }
                    ForEach(["在手表上开始同传。", "在 iPhone 上查看历史记录。"], id: \.self) { key in
                        HStack(alignment: .top, spacing: 8) {
                            Text("•").accessibilityHidden(true)
                            previewText(interfaceText(key))
                        }
                    }
                }
                .padding(.horizontal, CGFloat(styles.book.current.margin))
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 120)
            .accessibilityIdentifier("typography-preview")
        }
        .padding(16)
        .background(panel)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .background(InterpreterPalette.paper)
    }

    private var panel: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(InterpreterPalette.surface)
            .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(InterpreterPalette.outline, lineWidth: 1 / max(1, displayScale)).allowsHitTesting(false) }
    }

    private func previewText(_ text: String, scale: Double = 1, weight: UIFont.Weight = .regular, lines: Int = 0) -> some View {
        TranscriptParagraph(text: text, typography: styles.book.current, sizeScale: scale, weight: weight, maxLines: lines, selectable: false)
    }

    private func control(_ title: String, id: String, field: WritableKeyPath<TranscriptTypography, Double>,
                         range: ClosedRange<Double>, step: Double, digits: Int) -> some View {
        let value = styles.book.current[keyPath: field]
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text(interfaceText(title))
                Spacer(minLength: 8)
                Text(value, format: .number.precision(.fractionLength(digits)))
                    .monospacedDigit().foregroundStyle(.secondary)
                    .accessibilityIdentifier("typography-value-\(id)")
            }
            Slider(value: binding(field), in: range, step: step) {
                Text(interfaceText(title))
            }
            .accessibilityIdentifier("typography-\(id)")
        }
    }

    private func binding<Value>(_ field: WritableKeyPath<TranscriptTypography, Value>) -> Binding<Value> {
        Binding(get: { styles.book.current[keyPath: field] }, set: { newValue in
            styles.update {
                var value = $0.current
                value[keyPath: field] = newValue
                $0.edit(value)
            }
            feedback = ""
        })
    }

    private func save() {
        do {
            if try styles.update({ _ = try $0.saveTemplate(named: name) }) {
                enteringName = false
                name = ""
                feedback = interfaceText("模板已保存")
            }
        } catch let issue as TranscriptTypographyBook.NameIssue {
            switch issue {
            case .empty: feedback = interfaceText("请填写模板名称。")
            case .tooLong: feedback = interfaceText("模板名称最多 40 个字符。")
            case .duplicate: feedback = interfaceText("这个名称已经用过。")
            }
        } catch {
            feedback = interfaceText("无法读写排版设置")
        }
    }
}
#endif
