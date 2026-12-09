#if os(iOS)
import SwiftUI
import UIKit

final class TranscriptTypographyStore: ObservableObject {
    @Published private(set) var book = TranscriptTypographyBook()
    @Published private(set) var storageError = false
    @Published private(set) var loadError = false
    private let defaults = UserDefaults.standard

    init() { reload() }

    func reload() {
        do {
            book = try TranscriptTypographyBook.load(from: defaults)
            storageError = false
            loadError = false
        } catch { loadError = true }
    }

    @discardableResult
    func update(_ change: (inout TranscriptTypographyBook) throws -> Void) rethrows -> Bool {
        guard !loadError else { return false }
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
    var captions: [Caption]
    @State private var name = ""
    @State private var feedback = ""
    @State private var editingName = false
    @State private var showingDelete = false
    @FocusState private var nameFocused: Bool

    private var activeTemplate: TranscriptTemplate? {
        styles.book.templates.first { $0.id == styles.book.selectedID }
    }

    private var preview: Caption {
        captions.last(where: { $0.final && !$0.translated.isEmpty }) ??
            Caption(id: 0, source: "zh", original: "你好！", translated: "Xin chào!", final: true)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("实时预览").font(.headline).accessibilityAddTraits(.isHeader)
                    AquaPhoneCaptionRow(caption: preview, typography: styles.book.displayTypography,
                                        preset: styles.book.displayPreset, selectable: false)
                        .accessibilityIdentifier("typography-preview")
                }
                if styles.loadError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("旧模板无法打开，原有数据会保留。")
                            .accessibilityIdentifier("typography-storage-error")
                        Button("重新读取") { styles.reload() }.buttonStyle(.bordered)
                    }
                } else {
                    templates
                }
                if styles.storageError {
                    Text("无法读写排版设置").font(.footnote)
                        .accessibilityIdentifier("typography-storage-error")
                }
                if !feedback.isEmpty {
                    Text(feedback).font(.footnote).foregroundStyle(AquaParley.subdued)
                        .accessibilityIdentifier("typography-feedback")
                }
            }
            .padding(16)
            .frame(maxWidth: 720)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(AquaParley.ocean.ignoresSafeArea())
        .foregroundStyle(.white)
        .tint(AquaParley.cyan)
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

    private var templates: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("排版模板").font(.headline)
            ForEach(TranscriptPreset.allCases) { preset in
                let selected = activeTemplate == nil && styles.book.displayPreset == preset &&
                    styles.book.displayTypography == preset.typography
                templateButton(interfaceText(preset.title), selected: selected) {
                    if styles.update({ $0.select(preset) }) { feedback = interfaceText("模板已应用") }
                }
                .accessibilityIdentifier("typography-preset-\(preset.rawValue)")
            }
            ForEach(styles.book.templates) { template in
                templateButton(template.name, selected: template.id == activeTemplate?.id) {
                    if styles.update({ $0.select(template.id) }) { feedback = interfaceText("模板已应用") }
                }
                .accessibilityIdentifier("typography-saved-\(template.name)")
            }
            if editingName {
                TextField("模板名称", text: $name)
                    .textFieldStyle(.roundedBorder)
                    .focused($nameFocused)
                    .submitLabel(.done)
                    .onSubmit(save)
                    .accessibilityIdentifier("typography-template-name")
                Button("保存为模板", action: save)
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("typography-confirm-save")
            } else {
                Button("保存为模板") {
                    feedback = ""
                    editingName = true
                }
                .buttonStyle(.bordered)
                .accessibilityIdentifier("typography-save")
            }
            if activeTemplate != nil {
                Button("删除模板", role: .destructive) { showingDelete = true }
                    .buttonStyle(.bordered)
                    .accessibilityIdentifier("typography-delete")
            }
        }
    }

    private func templateButton(_ name: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Text(name).font(.body.weight(.semibold))
                Spacer(minLength: 12)
                if selected {
                    Image(systemName: "checkmark")
                        .foregroundStyle(AquaParley.cyan)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .frame(minHeight: 46)
            .background(selected ? AquaParley.active : AquaParley.surface, in: RoundedRectangle(cornerRadius: 12))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func save() {
        do {
            if try styles.update({ _ = try $0.saveTemplate(named: name) }) {
                nameFocused = false
                editingName = false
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
