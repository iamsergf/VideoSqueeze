import SwiftUI

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var isTargeted = false
    @State private var selectedID: UUID?

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 216)
            HStack(spacing: 0) {
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
                Theme.line.frame(width: 1)
                panel.frame(width: 272)
            }
            .background(Theme.main)
            .clipShape(UnevenRoundedRectangle(topLeadingRadius: 18))
        }
        .background(Theme.sidebar)
        .foregroundStyle(Theme.text)
        .tint(.white)
        .ignoresSafeArea()
        .overlay {
            if isTargeted {
                RoundedRectangle(cornerRadius: 10).strokeBorder(.white, lineWidth: 2)
                    .padding(3).ignoresSafeArea().allowsHitTesting(false)
            }
        }
        .dropDestination(for: URL.self) { urls, _ in
            model.add(urls)
            return true
        } isTargeted: { isTargeted = $0 }
        .frame(minWidth: 960, minHeight: 620)
        .preferredColorScheme(.dark)
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "film.stack")
                Text("VideoSqueeze").fontWeight(.semibold)
            }
            .font(.system(size: 14))
            .padding(.top, 48)
            .padding(.leading, 8)

            VStack(alignment: .leading, spacing: 0) {
                caption("Режим").padding(.leading, 8).padding(.bottom, 6)
                ForEach(CompressionMode.allCases) { mode in
                    ChoiceRow(title: mode.rawValue,
                              icon: mode == .quality ? "sparkles" : "arrow.down.right.and.arrow.up.left",
                              selected: model.settings.mode == mode) { model.settings.mode = mode }
                }

                VStack(alignment: .leading, spacing: 14) {
                    MenuField(title: "Кодек", selection: $model.settings.engine)
                    MenuField(title: "Макс. разрешение", selection: $model.settings.resolution)
                    Toggle(isOn: $model.settings.keepAudio) {
                        Text("Звук").font(.system(size: 13))
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .tint(Theme.good)
                }
                .padding(.top, 20)
            }
            .padding(.top, 24)
            .disabled(model.isRunning)
            .opacity(model.isRunning ? 0.45 : 1)

            Spacer(minLength: 16)

            Text(hint)
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.line))
        }
        .padding(12)
    }

    // MARK: - Main area

    private var content: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(title).font(.system(size: 18, weight: .semibold))
                Spacer()
                Button(action: model.openPanel) { Label("Добавить", systemImage: "plus") }
                Button("Очистить", action: model.clear)
                    .disabled(model.items.isEmpty || model.isRunning)
            }
            .buttonStyle(DarkButtonStyle())
            .padding(.horizontal, 24)
            .padding(.top, 22)
            .padding(.bottom, 18)

            if model.items.isEmpty {
                dropZone
            } else {
                stats
                Theme.line.frame(height: 1)
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(model.items) { item in
                            ItemRow(item: item, selected: item.id == shown?.id)
                                .onTapGesture { selectedID = item.id }
                                .contextMenu {
                                    if item.outputURL != nil {
                                        Button("Показать в Finder") { model.reveal(item) }
                                    }
                                    Button("Убрать из списка") { model.remove(item) }
                                        .disabled(item.status == .running)
                                }
                        }
                    }
                }
            }

            Text("Файлы сохраняются рядом с оригиналом (_compressed.mp4)")
                .font(.system(size: 12))
                .foregroundStyle(Theme.muted)
                .padding(.horizontal, 24)
                .padding(.vertical, 14)
        }
    }

    private var dropZone: some View {
        Button(action: model.openPanel) {
            VStack(spacing: 10) {
                Image(systemName: "arrow.down.to.line")
                    .font(.system(size: 20))
                    .frame(width: 52, height: 52)
                    .background(Theme.raised, in: Circle())
                    .padding(.bottom, 6)
                Text("Перетащите видео сюда").font(.system(size: 20, weight: .medium))
                Text("или нажмите, чтобы выбрать файлы")
                    .font(.system(size: 13)).foregroundStyle(Theme.muted)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.sidebar.opacity(0.6), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12)
                .strokeBorder(Color(white: 0.28), style: StrokeStyle(lineWidth: 1, dash: [5, 5])))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 24)
    }

    private var stats: some View {
        let done = model.items.filter { $0.status == .done }
        let before = done.reduce(Int64(0)) { $0 + $1.originalSize }
        let after = done.reduce(Int64(0)) { $0 + ($1.outputSize ?? 0) }
        return HStack(spacing: 0) {
            stat("Всего в списке", formatBytes(model.items.reduce(0) { $0 + $1.originalSize }),
                 Text(videoCount(model.items.count)))
            Theme.line.frame(width: 1, height: 64)
            stat("После сжатия", done.isEmpty ? "—" : formatBytes(after),
                 Text(done.isEmpty ? "пока ничего не готово" : "было \(formatBytes(before))"))
            Theme.line.frame(width: 1, height: 64)
            stat("Освобождено", done.isEmpty ? "—" : formatBytes(max(before - after, 0)), saved(before, after))
        }
        .padding(.horizontal, 8)
        .padding(.bottom, 18)
    }

    private func saved(_ before: Int64, _ after: Int64) -> Text {
        guard before > after, after > 0 else { return Text(" ") }
        let percent = Int((Double(before - after) / Double(before) * 100).rounded())
        return Text("−\(percent)%").foregroundStyle(Theme.good) + Text(" от исходного")
    }

    private func stat(_ name: String, _ value: String, _ note: Text) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            caption(name)
            Text(value).font(.system(size: 22, weight: .semibold)).monospacedDigit()
            note.font(.system(size: 12)).foregroundStyle(Theme.muted)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .padding(.horizontal, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - Right panel

    private var panel: some View {
        VStack(spacing: 0) {
            ZStack {
                TickGauge(value: overall)
                VStack(spacing: 4) {
                    Text(model.items.isEmpty ? "—" : "\(Int(overall * 100 + 0.001))%")
                        .font(.system(size: 34, weight: .semibold)).monospacedDigit()
                    Text(gaugeNote).font(.system(size: 12)).foregroundStyle(Theme.muted)
                }
            }
            .frame(height: 188)
            .padding(.top, 26)
            .accessibilityElement(children: .combine)

            Group {
                if model.isRunning {
                    Button("Остановить", action: model.stop).keyboardShortcut(.cancelAction)
                } else {
                    Button("Сжать", action: model.start)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!model.hasPending)
                }
            }
            .buttonStyle(DarkButtonStyle(prominent: true, fullWidth: true))
            .padding(.horizontal, 18)
            .padding(.bottom, 20)

            Theme.line.frame(height: 1)

            strength
                .padding(18)
                .disabled(model.isRunning)
                .opacity(model.isRunning ? 0.45 : 1)

            Theme.line.frame(height: 1)

            if let item = shown {
                ScrollView(showsIndicators: false) { details(item).padding(18) }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private var strength: some View {
        if model.settings.mode == .quality {
            VStack(alignment: .leading, spacing: 2) {
                caption("Размер файла").padding(.bottom, 6)
                ForEach(Level.allCases) { level in
                    ChoiceRow(title: level.rawValue, selected: model.settings.level == level) {
                        model.settings.level = level
                    }
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                caption("Каждый файл не больше")
                HStack(spacing: 8) {
                    TextField("МБ", value: $model.settings.targetSizeMB,
                              format: .number.precision(.fractionLength(0...1)))
                        .textFieldStyle(.plain)
                        .font(.system(size: 22, weight: .semibold))
                        .monospacedDigit()
                        .frame(width: 84)
                        .padding(.horizontal, 10)
                        .frame(height: 38)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 8))
                    Text("МБ").font(.system(size: 16, weight: .medium))
                    Spacer()
                    Stepper("Размер", value: $model.settings.targetSizeMB, in: 1...4000, step: 1).labelsHidden()
                }
                SizeSlider(megabytes: $model.settings.targetSizeMB)
                HStack {
                    Text("1 МБ")
                    Spacer()
                    Text("4 ГБ")
                }
                .font(.system(size: 12)).foregroundStyle(Theme.muted)
            }
        }
    }

    private func details(_ item: VideoItem) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(item.url.lastPathComponent)
                .font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
            detail("Было", formatBytes(item.originalSize))
            if let size = item.outputSize { detail("Стало", formatBytes(size)) }
            if let r = item.result {
                detail("Кадр", "\(Int(r.size.width))×\(Int(r.size.height))")
                detail("Частота", "\(Int(r.fps.rounded())) к/с")
            }
            HStack {
                Text("Статус").foregroundStyle(Theme.muted)
                Spacer()
                Text(item.statusName)
                    .font(.system(size: 12, weight: .medium))
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Theme.raised, in: Capsule())
            }
            if item.outputURL != nil {
                Button("Показать в Finder") { model.reveal(item) }
                    .buttonStyle(DarkButtonStyle(fullWidth: true))
                    .padding(.top, 4)
            }
        }
        .font(.system(size: 13))
    }

    private func detail(_ name: String, _ value: String) -> some View {
        HStack {
            Text(name).foregroundStyle(Theme.muted)
            Spacer()
            Text(value).monospacedDigit()
        }
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 12)).foregroundStyle(Theme.muted)
    }

    // MARK: - Derived values

    /// The row whose details are on the right: the user's pick, else the running one, else the last finished.
    private var shown: VideoItem? {
        model.items.first { $0.id == selectedID }
            ?? model.items.first { $0.status == .running }
            ?? model.items.last { $0.status == .done }
            ?? model.items.first
    }

    /// Progress of the whole queue, weighted by file size.
    private var overall: Double {
        let total = model.items.reduce(0.0) { $0 + Double($1.originalSize) }
        guard total > 0 else { return 0 }
        let ready = model.items.reduce(0.0) { sum, item in
            switch item.status {
            case .running: return sum + Double(item.originalSize) * item.progress
            case .done, .failed, .warning: return sum + Double(item.originalSize)
            case .pending, .cancelled: return sum
            }
        }
        return min(ready / total, 1)
    }

    private var gaugeNote: String {
        if model.items.isEmpty { return "нет файлов" }
        if let item = model.items.first(where: { $0.status == .running }) {
            return item.remaining.map { "файл: \($0)" } ?? "считаю время"
        }
        return "готово"
    }

    private var title: String {
        if model.items.isEmpty { return "Новое сжатие" }
        if let i = model.items.firstIndex(where: { $0.status == .running }) {
            return "Сжимаю \(i + 1) из \(model.items.count)"
        }
        return model.items.contains { $0.status == .pending || $0.status == .cancelled } ? "Очередь" : "Готово"
    }

    private func videoCount(_ n: Int) -> String { "\(n) видео" }

    private var hint: String {
        let engine: String
        switch model.settings.engine {
        case .x265: engine = "x265 сжимает лучше всего, но медленнее: 1080p в 2–3 раза быстрее реального времени, 4K заметно дольше."
        case .hardwareHEVC: engine = "Аппаратный кодер: за секунды, но файлы примерно вдвое больше, чем у x265."
        case .hardwareH264: engine = "H.264 открывается везде, даже на старых устройствах, но файлы самые большие."
        }
        if model.settings.mode == .targetSize {
            return engine + "\n\nРазрешение подбирается само, не ниже 480p. Если без «каши» не влезть, "
                + "приложение подскажет реальный минимум."
        }
        return engine
    }
}

struct ItemRow: View {
    let item: VideoItem
    let selected: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 8) {
                if let icon {
                    Image(systemName: icon).foregroundStyle(iconColor).font(.system(size: 12))
                }
                Text(item.url.lastPathComponent)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 12)
                trailing.font(.system(size: 13)).monospacedDigit().lineLimit(1).fixedSize()
            }
            switch item.status {
            case .running:
                TickBar(value: item.progress)
            case .done:
                TickBar(value: min(Double(item.outputSize ?? 0) / Double(max(item.originalSize, 1)), 1))
            default:
                EmptyView()
            }
            if let note {
                Text(note).font(.system(size: 12)).foregroundStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(selected ? Theme.sidebar : .clear)
        .overlay(alignment: .bottom) { Theme.line.frame(height: 1) }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }

    private var icon: String? {
        switch item.status {
        case .done: return "checkmark.circle.fill"
        case .failed: return "exclamationmark.triangle.fill"
        case .warning: return "exclamationmark.circle.fill"
        default: return nil
        }
    }

    private var iconColor: Color { item.status == .done ? Theme.good : Theme.bad }

    private var trailing: Text {
        let original = formatBytes(item.originalSize)
        switch item.status {
        case .running:
            return Text("\(original)   ").foregroundStyle(Theme.muted) + Text("\(Int(item.progress * 100))%")
        case .done:
            guard let out = item.outputSize, item.originalSize > 0 else { return Text(original) }
            let change = Double(out - item.originalSize) / Double(item.originalSize) * 100
            return Text("\(original) → ").foregroundStyle(Theme.muted) + Text("\(formatBytes(out))   ")
                + Text("\(change > 0 ? "+" : "−")\(Int(abs(change).rounded()))%")
                    .foregroundStyle(change > 0 ? Theme.bad : Theme.good)
        default:
            return Text(original).foregroundStyle(Theme.muted)
        }
    }

    private var note: String? {
        switch item.status {
        case .warning(let message): return message
        case .failed(let message): return "Ошибка: \(message)"
        case .cancelled: return "Отменено"
        case .done:
            guard let out = item.outputSize else { return nil }
            if let target = item.targetBytes, out > target { return "Не удалось уложиться в \(formatBytes(target))" }
            return out > item.originalSize ? "Файл уже был хорошо сжат" : nil
        default: return nil
        }
    }
}

extension VideoItem {
    var statusName: String {
        switch status {
        case .pending: return "В очереди"
        case .running: return "Сжимается"
        case .done: return "Готово"
        case .cancelled: return "Отменено"
        case .failed: return "Ошибка"
        case .warning: return "Не сжато"
        }
    }

    var remaining: String? {
        guard let start = startedAt, progress > 0.03 else { return nil }
        let left = Date().timeIntervalSince(start) * (1 - progress) / progress
        if left < 60 { return "~\(max(Int(left / 5) * 5, 5)) с" }
        return "~\(Int((left / 60).rounded(.up))) мин"
    }
}

func formatBytes(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file).locale(Locale(identifier: "ru_RU")))
}
