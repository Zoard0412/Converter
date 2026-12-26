import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @EnvironmentObject var model: AppModel
    @State private var dropTargeted = false

    var body: some View {
        VStack(spacing: 0) {
            if model.toolsMissing { ToolsMissingBanner() }
            HStack(spacing: 0) {
                QueueView()
                    .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
                Divider()
                InspectorView()
                    .frame(width: 400)
            }
            Divider()
            BottomBar()
        }
        .frame(minWidth: 980, minHeight: 620)
        .background(Color(nsColor: .windowBackgroundColor))
        .overlay {
            if dropTargeted {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 3, dash: [10, 6]))
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropTargeted) { model.handleDrop($0) }
        .toolbar {
            ToolbarItemGroup {
                Button { model.openPanel() } label: { Label(L("Hozzáadás"), systemImage: "plus") }
                    .help(L("Fájlok vagy mappák hozzáadása"))
                Button { model.removeSelected() } label: { Label(L("Eltávolítás"), systemImage: "minus") }
                    .disabled(model.selectedItem == nil || model.selectedItem?.status == .converting)
                    .help(L("A kijelölt fájl eltávolítása a listáról"))
                Button { model.clear() } label: { Label(L("Lista ürítése"), systemImage: "trash") }
                    .disabled(model.items.isEmpty)
                    .help(L("Az összes fájl eltávolítása a listáról"))
                SettingsLink { Label(L("Beállítások"), systemImage: "gearshape") }
                    .help(L("Beállítások"))
            }
        }
    }
}

struct ToolsMissingBanner: View {
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(L("Az ffmpeg nem található, ezért videó és hang nem alakítható át. Telepítés: brew install ffmpeg"))
                .font(.callout)
            Spacer()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(Color.yellow.opacity(0.15))
    }
}

// MARK: - Fájllista

struct QueueView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.items.isEmpty {
            EmptyQueueView()
        } else {
            List(selection: $model.selection) {
                ForEach(model.items) { item in
                    QueueRow(item: item, model: model)
                        .tag(item.id)
                        .contextMenu {
                            if item.resultURL != nil {
                                Button(L("Megjelenítés a Finderben")) { model.reveal(item) }
                            }
                            Button(L("Forrás megjelenítése a Finderben")) {
                                NSWorkspace.shared.activateFileViewerSelecting([item.url])
                            }
                            Divider()
                            Button(L("Eltávolítás a listáról")) { model.remove(item) }
                                .disabled(item.status == .converting)
                        }
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
            .onDeleteCommand { model.removeSelected() }
        }
    }
}

struct EmptyQueueView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "arrow.down.doc")
                .font(.system(size: 52, weight: .light))
                .foregroundStyle(.secondary)
            Text(L("Húzd ide a fájlokat"))
                .font(.title2.weight(.semibold))
            Text(L("Videó, hang és kép – bármilyen formátumból bármilyenbe.\nMappát is behúzhatsz."))
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            Button(L("Fájlok kiválasztása…")) { model.openPanel() }
                .controlSize(.large)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(30)
    }
}

struct Thumbnail: View {
    let image: NSImage?
    let kind: MediaKind?

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.15))
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: kind?.symbol ?? "doc")
                    .font(.system(size: 18))
                    .foregroundStyle(.secondary)
            }
        }
        .frame(width: 52, height: 52)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct QueueRow: View {
    @ObservedObject var item: QueueItem
    /// Szándékosan nem megfigyelt: egy sor csak a saját eleme változásakor rajzolódjon újra.
    let model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Thumbnail(image: item.thumbnail, kind: item.info?.kind)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.url.lastPathComponent)
                    .font(.system(size: 13, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                if let info = item.info {
                    Text(info.summary + " · " + Fmt.bytes(info.fileSize))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 9, weight: .bold))
                        Text(item.targetSummary)
                            .lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(detailColor)
                } else if case .unsupported(let message) = item.status {
                    Text(message).font(.caption).foregroundStyle(.red).lineLimit(2)
                } else {
                    Text(L("Elemzés…")).font(.caption).foregroundStyle(.secondary)
                }
                if case .failed(let message) = item.status {
                    Text(message).font(.caption2).foregroundStyle(.red).lineLimit(2)
                }
                if item.status == .converting {
                    ProgressView(value: item.progress)
                        .progressViewStyle(.linear)
                        .controlSize(.small)
                }
            }
            Spacer(minLength: 8)
            statusView
                .frame(minWidth: 92, alignment: .trailing)
        }
        .padding(.vertical, 4)
    }

    private var detailColor: Color {
        item.plan.blocked ? .red : .accentColor
    }

    @ViewBuilder
    private var statusView: some View {
        switch item.status {
        case .probing:
            ProgressView().controlSize(.small)
        case .ready:
            if item.plan.blocked {
                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
            } else {
                VStack(alignment: .trailing, spacing: 2) {
                    Text("≈ " + Fmt.bytes(item.estimate.bytes))
                        .font(.system(size: 13, weight: .semibold))
                        .monospacedDigit()
                    if let info = item.info {
                        Text(Fmt.percentChange(from: info.fileSize, to: item.estimate.bytes))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
            }
        case .waiting:
            Text(L("Várakozik")).font(.caption).foregroundStyle(.secondary)
        case .converting:
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(Int(item.progress * 100))%")
                    .font(.system(size: 13, weight: .semibold))
                    .monospacedDigit()
                if let remaining = item.remaining {
                    Text(L("még {1}", remaining < 10 ? L("{1} mp", Int(remaining.rounded())) : Fmt.duration(remaining)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                } else if let speed = item.speed, speed > 0 {
                    Text(L("{1}× sebesség", Fmt.num(speed, speed < 10 ? 1 : 0)))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        case .done:
            HStack(spacing: 8) {
                VStack(alignment: .trailing, spacing: 2) {
                    HStack(spacing: 4) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        Text(Fmt.bytes(item.resultSize))
                            .font(.system(size: 13, weight: .semibold))
                            .monospacedDigit()
                    }
                    if let info = item.info {
                        Text(Fmt.percentChange(from: info.fileSize, to: item.resultSize))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .monospacedDigit()
                    }
                }
                Button { model.reveal(item) } label: { Image(systemName: "magnifyingglass.circle") }
                    .buttonStyle(.borderless)
                    .help(L("Megjelenítés a Finderben"))
            }
        case .failed:
            Label(L("Hiba"), systemImage: "xmark.octagon.fill")
                .font(.caption)
                .foregroundStyle(.red)
        case .cancelled:
            Text(L("Megszakítva")).font(.caption).foregroundStyle(.secondary)
        case .unsupported:
            Image(systemName: "questionmark.circle").foregroundStyle(.secondary)
        }
    }
}

// MARK: - Alsó sáv

struct BottomBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "folder")
                .foregroundStyle(.secondary)
            Text(L("Mentés helye:"))
            Picker(L("Mentés helye"), selection: outputBinding) {
                Text(L("A forrásfájl mappája")).tag(OutputMode.source)
                Text(model.customFolder.map { L("„{1}” mappa", $0.lastPathComponent) } ?? L("Egyéni mappa…")).tag(OutputMode.custom)
            }
            .labelsHidden()
            .frame(width: 210)
            Button(L("Tallózás…")) { model.chooseOutputFolder() }
            if model.outputMode == .custom, let folder = model.customFolder {
                Text(folder.path)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(folder.path)
            }
            Spacer(minLength: 12)
            if model.isConverting {
                Text("\(min(model.batchDone + 1, model.batchTotal)) / \(model.batchTotal)")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                ProgressView(value: model.overallProgress)
                    .frame(width: 150)
                Button(model.isPaused ? L("Folytatás") : L("Szünet")) { model.togglePause() }
                Button(L("Megszakítás"), role: .cancel) { model.cancel() }
            } else {
                if model.pendingCount > 0 {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(L("{1} fájl", model.pendingCount))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text(L("összesen ≈") + " " + Fmt.bytes(model.totalEstimate))
                            .font(.callout.weight(.medium))
                            .monospacedDigit()
                    }
                }
                Button {
                    model.start()
                } label: {
                    Label(L("Konvertálás"), systemImage: "arrow.triangle.2.circlepath")
                        .padding(.horizontal, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .keyboardShortcut(.return, modifiers: .command)
                .disabled(model.pendingCount == 0 || model.toolsMissing)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var outputBinding: Binding<OutputMode> {
        Binding(
            get: { model.outputMode },
            set: { mode in
                if mode == .custom, model.customFolder == nil {
                    model.chooseOutputFolder()
                } else {
                    model.outputMode = mode
                }
            }
        )
    }
}
