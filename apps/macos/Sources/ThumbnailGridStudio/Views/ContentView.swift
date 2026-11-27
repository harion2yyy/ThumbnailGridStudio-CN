import AppKit
import AVFoundation
import SwiftUI

private struct SendableImageBox: @unchecked Sendable {
    let image: NSImage?
}

@MainActor
final class VideoCoverThumbnailStore: ObservableObject {
    private var cache: [URL: NSImage] = [:]
    private var loadingURLs: Set<URL> = []

    func thumbnail(for url: URL) -> NSImage? {
        cache[url]
    }

    func prepareIfNeeded(for item: VideoItem) {
        let url = item.url
        guard cache[url] == nil, !loadingURLs.contains(url) else { return }
        loadingURLs.insert(url)

        Task {
            if item.resolution == .zero || item.duration == 0 || item.bitrateBitsPerSecond == 0 {
                if let metadata = try? await VideoProcessingService.loadRenderMetadata(for: url) {
                    if item.duration == 0 { item.duration = metadata.duration }
                    if item.resolution == .zero { item.resolution = metadata.resolution }
                    if item.bitrateBitsPerSecond == 0 { item.bitrateBitsPerSecond = metadata.bitrateBitsPerSecond }
                    if item.videoCodec.isEmpty { item.videoCodec = metadata.videoCodec }
                    if item.audioCodecs.isEmpty { item.audioCodecs = metadata.audioCodecs }
                    item.objectWillChange.send()
                }
            }

            let duration = item.duration
            let box = await Task.detached(priority: .utility) { () -> SendableImageBox in
                let asset = AVURLAsset(url: url)
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 220, height: 140)
                let targetSec = duration > 2 ? min(5.0, duration * 0.1) : 0.5
                let targetTime = CMTime(seconds: targetSec, preferredTimescale: 600)

                if let cgImg = (try? generator.copyCGImage(at: targetTime, actualTime: nil)) ??
                    (try? generator.copyCGImage(at: .zero, actualTime: nil)) {
                    let nsImg = NSImage(cgImage: cgImg, size: NSSize(width: cgImg.width, height: cgImg.height))
                    return SendableImageBox(image: nsImg)
                }

                #if arch(arm64)
                let archName = "arm64"
                #else
                let archName = "x86_64"
                #endif
                if let ffmpegURL = Bundle.main.resourceURL?
                    .appendingPathComponent("Tools", isDirectory: true)
                    .appendingPathComponent(archName, isDirectory: true)
                    .appendingPathComponent("ffmpeg"),
                   FileManager.default.isExecutableFile(atPath: ffmpegURL.path) {
                    let proc = Process()
                    proc.executableURL = ffmpegURL
                    let seekStr = duration > 2 ? String(format: "%.1f", min(5.0, duration * 0.1)) : "0.5"
                    proc.arguments = [
                        "-hide_banner", "-loglevel", "error",
                        "-ss", seekStr, "-i", url.path,
                        "-frames:v", "1", "-vf", "scale=220:-1",
                        "-f", "image2pipe", "-vcodec", "png", "-"
                    ]
                    let outPipe = Pipe()
                    proc.standardOutput = outPipe
                    proc.standardError = Pipe()
                    if (try? proc.run()) != nil {
                        let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                        proc.waitUntilExit()
                        if !data.isEmpty, let img = NSImage(data: data) {
                            return SendableImageBox(image: img)
                        }
                    }
                }

                return SendableImageBox(image: nil)
            }.value

            if let image = box.image {
                self.cache[url] = image
                self.objectWillChange.send()
            }
            self.loadingURLs.remove(url)
        }
    }
}

// MARK: - Native AppKit TableView with Marquee Drag Selection, Multi-Select, Cmd+A & Arrow Keys

@MainActor
private final class MarqueeSelectableTableView: NSTableView {
    var onDeleteShortcut: (() -> Void)?
    var onDropFileURLs: (([URL]) -> Void)?
    var onRevealInFinderMenu: (() -> Void)?
    var onRevealExportedMenu: (() -> Void)?
    var hasExportedInSelection: (() -> Bool)?

    private var marqueeAnchorPoint: NSPoint?
    private var marqueeBaseSelection = IndexSet()
    private var marqueeOverlayView: NSView?
    private var didDragMarquee = false

    override var acceptsFirstResponder: Bool { true }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return .copy
        }
        return []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) {
            return .copy
        }
        return []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let urls = sender.draggingPasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL], !urls.isEmpty else {
            return false
        }
        onDropFileURLs?(urls)
        return true
    }

    override func keyDown(with event: NSEvent) {
        // Delete (51) or Forward Delete (117)
        if event.keyCode == 51 || event.keyCode == 117 {
            if !selectedRowIndexes.isEmpty {
                onDeleteShortcut?()
                return
            }
        }
        super.keyDown(with: event)
    }

    override func selectAll(_ sender: Any?) {
        guard numberOfRows > 0 else { return }
        selectRowIndexes(IndexSet(integersIn: 0..<numberOfRows), byExtendingSelection: false)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        let clickedRow = row(at: point)
        if clickedRow >= 0 && !selectedRowIndexes.contains(clickedRow) {
            selectRowIndexes(IndexSet(integer: clickedRow), byExtendingSelection: false)
        }
        guard !selectedRowIndexes.isEmpty else { return nil }

        let menu = NSMenu()
        let revealItem = NSMenuItem(
            title: "在 Finder 中显示原视频",
            action: #selector(handleRevealSource),
            keyEquivalent: ""
        )
        revealItem.target = self
        menu.addItem(revealItem)

        if hasExportedInSelection?() == true {
            let revealOut = NSMenuItem(
                title: "在 Finder 中显示导出的缩略图",
                action: #selector(handleRevealExported),
                keyEquivalent: ""
            )
            revealOut.target = self
            menu.addItem(revealOut)
        }

        menu.addItem(.separator())

        let removeTitle = selectedRowIndexes.count > 1
            ? "从列表中移除选中的 \(selectedRowIndexes.count) 项"
            : "从列表中移除"
        let removeItem = NSMenuItem(
            title: removeTitle,
            action: #selector(handleRemoveSelected),
            keyEquivalent: ""
        )
        removeItem.target = self
        menu.addItem(removeItem)

        return menu
    }

    @objc private func handleRevealSource() {
        onRevealInFinderMenu?()
    }

    @objc private func handleRevealExported() {
        onRevealExportedMenu?()
    }

    @objc private func handleRemoveSelected() {
        onDeleteShortcut?()
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let startPoint = convert(event.locationInWindow, from: nil)
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isCommand = flags.contains(.command)
        let isShift = flags.contains(.shift)
        let hitRow = row(at: startPoint)

        // Shift click uses native contiguous range selection immediately
        if isShift && hitRow >= 0 {
            super.mouseDown(with: event)
            return
        }

        marqueeAnchorPoint = startPoint
        didDragMarquee = false
        marqueeBaseSelection = isCommand ? selectedRowIndexes : IndexSet()

        // Single click initial feedback before potential drag
        if hitRow >= 0 {
            if isCommand {
                var toggled = selectedRowIndexes
                if toggled.contains(hitRow) {
                    toggled.remove(hitRow)
                } else {
                    toggled.insert(hitRow)
                }
                selectRowIndexes(toggled, byExtendingSelection: false)
            } else if !selectedRowIndexes.contains(hitRow) || selectedRowIndexes.count > 1 {
                selectRowIndexes(IndexSet(integer: hitRow), byExtendingSelection: false)
            }
        } else if !isCommand {
            deselectAll(nil)
        }

        // Track mouse drag for rubber-band marquee selection
        guard let win = window else { return }
        var keepTracking = true
        while keepTracking {
            guard let nextEvent = win.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) else { break }
            switch nextEvent.type {
            case .leftMouseDragged:
                autoscroll(with: nextEvent)
                let currentPoint = convert(nextEvent.locationInWindow, from: nil)
                let dx = abs(currentPoint.x - startPoint.x)
                let dy = abs(currentPoint.y - startPoint.y)

                if !didDragMarquee && (dx > 4 || dy > 4) {
                    didDragMarquee = true
                    let box = NSView(frame: .zero)
                    box.wantsLayer = true
                    box.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.16).cgColor
                    box.layer?.borderColor = NSColor.controlAccentColor.withAlphaComponent(0.75).cgColor
                    box.layer?.borderWidth = 1.0
                    addSubview(box)
                    marqueeOverlayView = box
                }

                if didDragMarquee {
                    let selectionRect = NSRect(
                        x: min(startPoint.x, currentPoint.x),
                        y: min(startPoint.y, currentPoint.y),
                        width: max(1, abs(currentPoint.x - startPoint.x)),
                        height: max(1, abs(currentPoint.y - startPoint.y))
                    )
                    marqueeOverlayView?.frame = selectionRect

                    let coveredRows = rows(in: selectionRect)
                    var hitSet = IndexSet()
                    if coveredRows.length > 0 {
                        let lower = max(0, coveredRows.location)
                        let upper = min(numberOfRows, coveredRows.location + coveredRows.length)
                        for idx in lower..<upper {
                            if rect(ofRow: idx).intersects(selectionRect) {
                                hitSet.insert(idx)
                            }
                        }
                    }

                    let combined: IndexSet
                    if isCommand {
                        combined = marqueeBaseSelection.symmetricDifference(hitSet)
                    } else {
                        combined = hitSet
                    }
                    if selectedRowIndexes != combined {
                        selectRowIndexes(combined, byExtendingSelection: false)
                    }
                }

            case .leftMouseUp:
                keepTracking = false
            default:
                break
            }
        }

        marqueeOverlayView?.removeFromSuperview()
        marqueeOverlayView = nil
        marqueeAnchorPoint = nil
    }
}

@MainActor
private struct NativeVideoLibraryTable: NSViewRepresentable {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var thumbStore: VideoCoverThumbnailStore
    @Binding var selectedIDs: Set<UUID>
    let onDeleteSelected: () -> Void
    let onRevealSource: () -> Void
    let onRevealExported: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let tableView = MarqueeSelectableTableView()
        tableView.headerView = nil
        tableView.style = .plain
        tableView.intercellSpacing = .zero
        tableView.rowHeight = 58
        tableView.allowsMultipleSelection = true
        tableView.allowsEmptySelection = true
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.backgroundColor = .textBackgroundColor
        tableView.gridStyleMask = .solidHorizontalGridLineMask
        tableView.gridColor = NSColor.separatorColor.withAlphaComponent(0.35)
        tableView.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        tableView.registerForDraggedTypes([.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")])

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("VideoRowColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)

        tableView.delegate = context.coordinator
        tableView.dataSource = context.coordinator

        let coordinator = context.coordinator
        tableView.onDeleteShortcut = { [weak coordinator] in
            coordinator?.parent.onDeleteSelected()
        }
        tableView.onDropFileURLs = { [weak coordinator] urls in
            guard let vm = coordinator?.parent.viewModel else { return }
            Task {
                await vm.addVideos(from: urls)
            }
        }
        tableView.onRevealInFinderMenu = { [weak coordinator] in
            coordinator?.parent.onRevealSource()
        }
        tableView.onRevealExportedMenu = { [weak coordinator] in
            coordinator?.parent.onRevealExported()
        }
        tableView.hasExportedInSelection = { [weak coordinator] in
            guard let coordinator else { return false }
            let ids = coordinator.parent.selectedIDs
            return coordinator.parent.viewModel.videos.contains { item in
                guard ids.contains(item.id) else { return false }
                if case .exported = item.status { return true }
                return false
            }
        }

        context.coordinator.tableView = tableView
        scrollView.documentView = tableView
        return scrollView
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let tableView = context.coordinator.tableView else { return }

        let currentIDs = viewModel.videos.map(\.id)
        let structureChanged = (currentIDs != context.coordinator.cachedVideoIDs)
        let gridKey = "\(settings.rows)x\(settings.columns)"
        let gridChanged = (gridKey != context.coordinator.cachedGridKey)

        if structureChanged || gridChanged {
            context.coordinator.cachedVideoIDs = currentIDs
            context.coordinator.cachedGridKey = gridKey
            context.coordinator.isProgrammaticSync = true
            tableView.reloadData()
            context.coordinator.isProgrammaticSync = false
        }

        // Sync SwiftUI selection -> NSTableView selection
        var targetIndexes = IndexSet()
        for (idx, item) in viewModel.videos.enumerated() where selectedIDs.contains(item.id) {
            targetIndexes.insert(idx)
        }
        if targetIndexes.isEmpty, let primaryID = viewModel.selectedVideoID,
           let idx = viewModel.videos.firstIndex(where: { $0.id == primaryID }) {
            targetIndexes.insert(idx)
        }

        if tableView.selectedRowIndexes != targetIndexes {
            context.coordinator.isProgrammaticSync = true
            tableView.selectRowIndexes(targetIndexes, byExtendingSelection: false)
            context.coordinator.isProgrammaticSync = false
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate {
        var parent: NativeVideoLibraryTable
        weak var tableView: MarqueeSelectableTableView?
        var cachedVideoIDs: [UUID] = []
        var cachedGridKey: String = ""
        var isProgrammaticSync = false

        init(parent: NativeVideoLibraryTable) {
            self.parent = parent
        }

        func numberOfRows(in tableView: NSTableView) -> Int {
            parent.viewModel.videos.count
        }

        func tableView(_ tableView: NSTableView, validateDrop info: NSDraggingInfo, proposedRow row: Int, proposedDropOperation dropOperation: NSTableView.DropOperation) -> NSDragOperation {
            let pb = info.draggingPasteboard
            if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
                tableView.setDropRow(-1, dropOperation: .on)
                return .copy
            }
            if let paths = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String], !paths.isEmpty {
                tableView.setDropRow(-1, dropOperation: .on)
                return .copy
            }
            return []
        }

        func tableView(_ tableView: NSTableView, acceptDrop info: NSDraggingInfo, row: Int, dropOperation: NSTableView.DropOperation) -> Bool {
            let pb = info.draggingPasteboard
            var urls: [URL] = []
            if let readURLs = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !readURLs.isEmpty {
                urls = readURLs
            } else if let paths = pb.propertyList(forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")) as? [String] {
                urls = paths.map { URL(fileURLWithPath: $0) }
            }
            guard !urls.isEmpty else { return false }
            let vm = parent.viewModel
            Task {
                await vm.addVideos(from: urls)
            }
            return true
        }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            58
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
            guard parent.viewModel.videos.indices.contains(row) else { return nil }
            let item = parent.viewModel.videos[row]
            let cellID = NSUserInterfaceItemIdentifier("VideoHostingCell")

            let formattedDur = parent.viewModel.formattedDuration(for: item)
            let rootView = VideoTableRowContent(
                item: item,
                settings: parent.settings,
                thumbStore: parent.thumbStore,
                formattedDuration: formattedDur
            )

            if let existing = tableView.makeView(withIdentifier: cellID, owner: nil) as? NSHostingView<VideoTableRowContent> {
                existing.rootView = rootView
                return existing
            } else {
                let hosting = NSHostingView(rootView: rootView)
                hosting.identifier = cellID
                return hosting
            }
        }

        func tableViewSelectionDidChange(_ notification: Notification) {
            guard !isProgrammaticSync, let tableView else { return }
            let indexes = tableView.selectedRowIndexes
            let videos = parent.viewModel.videos

            var newIDs = Set<UUID>()
            var orderedSelected: [UUID] = []
            for idx in indexes where videos.indices.contains(idx) {
                let id = videos[idx].id
                newIDs.insert(id)
                orderedSelected.append(id)
            }

            if parent.selectedIDs != newIDs {
                parent.selectedIDs = newIDs
            }

            if let currentPrimary = parent.viewModel.selectedVideoID, newIDs.contains(currentPrimary) && newIDs.count > 1 {
                // Keep current preview stable when extending multi-selection
            } else {
                parent.viewModel.selectedVideoID = orderedSelected.last
            }
        }
    }
}


@MainActor
private final class WindowLevelDropOverlayNSView: NSView {
    var onTargetChanged: ((Bool) -> Void)?
    var onDropURLs: (([URL]) -> Void)?

    private static let legacyFilenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes([.fileURL, Self.legacyFilenamesType])
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes([.fileURL, Self.legacyFilenamesType])
    }

    // 不拦截任何正常点击、框选、滚动，仅处理 Finder 拖入事件
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    private func extractURLs(from info: NSDraggingInfo) -> [URL] {
        let pb = info.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            return urls
        }
        if let paths = pb.propertyList(forType: Self.legacyFilenamesType) as? [String], !paths.isEmpty {
            return paths.map { URL(fileURLWithPath: $0) }
        }
        return []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        let valid = !extractURLs(from: sender).isEmpty
        onTargetChanged?(valid)
        return valid ? .copy : []
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let valid = !extractURLs(from: sender).isEmpty
        return valid ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onTargetChanged?(false)
    }

    override func draggingEnded(_ sender: NSDraggingInfo) {
        onTargetChanged?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onTargetChanged?(false)
        let urls = extractURLs(from: sender)
        guard !urls.isEmpty else { return false }
        onDropURLs?(urls)
        return true
    }
}

@MainActor
private struct NativeWindowDropCatcher: NSViewRepresentable {
    @Binding var isTargeted: Bool
    let onDropURLs: ([URL]) -> Void

    func makeNSView(context: Context) -> WindowLevelDropOverlayNSView {
        let view = WindowLevelDropOverlayNSView()
        view.onTargetChanged = { targeted in
            DispatchQueue.main.async {
                self.isTargeted = targeted
            }
        }
        view.onDropURLs = { urls in
            DispatchQueue.main.async {
                self.onDropURLs(urls)
            }
        }
        return view
    }

    func updateNSView(_ nsView: WindowLevelDropOverlayNSView, context: Context) {
        nsView.onTargetChanged = { targeted in
            DispatchQueue.main.async {
                self.isTargeted = targeted
            }
        }
        nsView.onDropURLs = { urls in
            DispatchQueue.main.async {
                self.onDropURLs(urls)
            }
        }
    }
}

@MainActor
struct ContentView: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var settings: AppSettings
    @StateObject private var thumbStore: VideoCoverThumbnailStore

    @State private var selectedVideoIDs: Set<UUID> = []
    @State private var isDropTargeted = false
    @State private var showExportModal = false
    @State private var showVideoInfoPopover = false

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _settings = ObservedObject(wrappedValue: viewModel.settings)
        _thumbStore = StateObject(wrappedValue: VideoCoverThumbnailStore())
    }

    var body: some View {
        ZStack {
            VStack(spacing: 0) {
                HSplitView {
                    leftLibraryPane
                        .frame(minWidth: 460, idealWidth: 530, maxWidth: .infinity)

                    PreviewPane(viewModel: viewModel)
                        .frame(minWidth: 390, idealWidth: 450, maxWidth: 560)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                Divider()

                bottomStatusBar
            }

            if isDropTargeted {
                RoundedRectangle(cornerRadius: 16)
                    .strokeBorder(style: StrokeStyle(lineWidth: 3, dash: [10]))
                    .foregroundStyle(Color.accentColor)
                    .padding(18)
                    .overlay {
                        VStack(spacing: 10) {
                            Image(systemName: "square.and.arrow.down")
                                .font(.system(size: 34, weight: .semibold))
                            Text("松开鼠标导入视频")
                                .font(.title3)
                                .fontWeight(.semibold)
                        }
                        .padding(28)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                    }
                    .allowsHitTesting(false)
            }

            if showExportModal {
                Color.black.opacity(0.25)
                    .ignoresSafeArea()

                ExportBatchProgressModal(
                    viewModel: viewModel,
                    settings: settings,
                    thumbStore: thumbStore,
                    onClose: { showExportModal = false }
                )
            }
        }
        .frame(minWidth: 940, idealWidth: 1060, minHeight: 620, idealHeight: 700)
        .sheet(isPresented: $viewModel.isShowingSettings) {
            SettingsView(
                settings: settings,
                backgroundColor: viewModel.backgroundColorBinding(),
                metadataTextColor: viewModel.metadataTextColorBinding()
            )
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                TopToolbarIconLabelButton(
                    title: "导入",
                    systemImage: "plus",
                    isDisabled: viewModel.isRendering || viewModel.isExporting
                ) {
                    viewModel.chooseVideos()
                }

                TopToolbarIconLabelButton(
                    title: "首选项",
                    systemImage: "wrench.and.screwdriver.fill",
                    isDisabled: false
                ) {
                    viewModel.isShowingSettings = true
                }

                TopToolbarIconLabelButton(
                    title: "导出",
                    systemImage: "arrow.right.doc.on.clipboard",
                    isDisabled: viewModel.videos.isEmpty || viewModel.isRendering || viewModel.isExporting
                ) {
                    startBatchExport()
                }
            }
        }
        .alert(AppStrings.errorTitle, isPresented: Binding(
            get: { viewModel.lastError != nil },
            set: { isPresented in
                if !isPresented {
                    viewModel.lastError = nil
                }
            }
        )) {
            Button(AppStrings.ok, role: .cancel) {}
        } message: {
            Text(viewModel.lastError ?? "")
        }
        .onChange(of: settings.renderKey) { _ in
            viewModel.invalidatePreviews()
        }
        .onChange(of: viewModel.videos.map(\.id)) { currentIDs in
            let validSet = Set(currentIDs)
            selectedVideoIDs = selectedVideoIDs.intersection(validSet)
            if selectedVideoIDs.isEmpty, let primary = viewModel.selectedVideoID, validSet.contains(primary) {
                selectedVideoIDs = [primary]
            }
        }
        .onDeleteCommand {
            deleteCurrentSelection()
        }
        .background(
            NativeWindowDropCatcher(isTargeted: $isDropTargeted) { urls in
                Task {
                    await viewModel.addVideos(from: urls)
                }
            }
        )
    }

    // MARK: - Left Multi-Column Table Pane

    private var leftLibraryPane: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                headerCell("缩略图", width: 82)
                headerDivider
                headerCell("标题", width: nil)
                headerDivider
                headerCell("网格", width: 54)
                headerDivider
                headerCell("预览", width: 76)
                headerDivider
                headerCell("细节", width: 150)
            }
            .frame(height: 26)
            .background(Color(nsColor: .controlBackgroundColor))

            Divider()

            if viewModel.isImporting {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("正在导入视频...")
                            .font(.caption)
                            .fontWeight(.medium)
                        Spacer()
                        Text("\(viewModel.importCompletedCount) / \(viewModel.importTotalCount)")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    ProgressView(value: viewModel.importProgress)
                        .progressViewStyle(.linear)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.08))
                Divider()
            }

            if viewModel.videos.isEmpty {
                emptyDropPlaceholder
            } else {
                NativeVideoLibraryTable(
                    viewModel: viewModel,
                    settings: settings,
                    thumbStore: thumbStore,
                    selectedIDs: $selectedVideoIDs,
                    onDeleteSelected: { deleteCurrentSelection() },
                    onRevealSource: { revealSelectedSourcesInFinder() },
                    onRevealExported: { revealSelectedExportsInFinder() }
                )
            }
        }
        .background(Color(nsColor: .textBackgroundColor))
    }

    private var emptyDropPlaceholder: some View {
        ZStack(alignment: .bottomLeading) {
            Color(nsColor: .textBackgroundColor)

            VStack {
                Spacer()
                Button {
                    viewModel.chooseVideos()
                } label: {
                    RoundedRectangle(cornerRadius: 20)
                        .strokeBorder(style: StrokeStyle(lineWidth: 3.5, lineCap: .round, dash: [14, 10]))
                        .foregroundStyle(Color.secondary.opacity(0.45))
                        .frame(width: 112, height: 112)
                        .overlay {
                            Image(systemName: "arrow.down")
                                .font(.system(size: 46, weight: .bold))
                                .foregroundStyle(Color.secondary.opacity(0.45))
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("点击选择视频或直接将视频拖入此处")
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

            HStack(spacing: 10) {
                Button {
                    viewModel.isShowingSettings = true
                } label: {
                    Image(systemName: "questionmark")
                        .font(.system(size: 11, weight: .semibold))
                        .frame(width: 20, height: 20)
                        .background(Circle().stroke(Color.secondary.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.chooseVideos()
                } label: {
                    Text("导入视频")
                        .frame(width: 136)
                }
                .controlSize(.regular)
            }
            .padding(12)
        }
    }

    // MARK: - Bottom Status Bar

    private var hasAnySelection: Bool {
        !effectiveSelectedIDs.isEmpty
    }

    private var effectiveSelectedIDs: Set<UUID> {
        if !selectedVideoIDs.isEmpty {
            return selectedVideoIDs
        }
        if let single = viewModel.selectedVideoID {
            return [single]
        }
        return []
    }

    private var bottomStatusBar: some View {
        HStack(spacing: 12) {
            HStack(spacing: 0) {
                footerActionButton("plus", help: "导入视频", disabled: false) {
                    viewModel.chooseVideos()
                }
                footerDivider
                footerActionButton("minus", help: "移除选中的视频 (Delete)", disabled: !hasAnySelection) {
                    deleteCurrentSelection()
                }
                footerDivider
                footerActionButton("trash", help: "清空全部视频", disabled: viewModel.videos.isEmpty) {
                    selectedVideoIDs.removeAll()
                    viewModel.clearAll()
                }
                footerDivider
                footerActionButton("magnifyingglass", help: "在 Finder 中显示选中项", disabled: !hasAnySelection) {
                    revealSelectedInFinder()
                }
                footerDivider
                footerActionButton("info.circle.fill", help: "查看当前视频详情", disabled: viewModel.selectedVideo == nil) {
                    showVideoInfoPopover.toggle()
                }
                .popover(isPresented: $showVideoInfoPopover) {
                    if let item = viewModel.selectedVideo {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(item.fileName).font(.headline)
                            Text("路径：\(item.url.path)").font(.caption).foregroundStyle(.secondary)
                            Text("文件大小：\(viewModel.formattedSize(for: item))").font(.caption)
                            if !item.videoCodec.isEmpty {
                                Text("视频编码：\(item.videoCodec)").font(.caption)
                            }
                            Text("当前状态：\(item.status.label)").font(.caption)
                        }
                        .padding(14)
                        .frame(maxWidth: 420)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 0.8)
            )

            Spacer()

            Text(statusSummaryText)
                .font(.system(size: 12))
                .foregroundStyle(.primary.opacity(0.85))

            Spacer()
            Spacer().frame(width: 120)
        }
        .padding(.horizontal, 12)
        .frame(height: 32)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var statusSummaryText: String {
        let base = "库中的 \(viewModel.videos.count) 个文件，总持续时间：\(totalDurationFormatted)"
        if selectedVideoIDs.count > 1 {
            return "\(base)（已选 \(selectedVideoIDs.count) 项）"
        }
        return base
    }

    // MARK: - Selection & Export Actions

    private func deleteCurrentSelection() {
        let ids = effectiveSelectedIDs
        guard !ids.isEmpty else { return }
        viewModel.removeVideos(withIDs: ids)
        if let nextID = viewModel.selectedVideoID {
            selectedVideoIDs = [nextID]
        } else {
            selectedVideoIDs.removeAll()
        }
    }

    private func revealSelectedSourcesInFinder() {
        let ids = effectiveSelectedIDs
        let urls = viewModel.videos.filter { ids.contains($0.id) }.map(\.url)
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func revealSelectedExportsInFinder() {
        let ids = effectiveSelectedIDs
        let urls: [URL] = viewModel.videos.compactMap { item in
            guard ids.contains(item.id) else { return nil }
            if case .exported(let url) = item.status, FileManager.default.fileExists(atPath: url.path) {
                return url
            }
            return nil
        }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func revealSelectedInFinder() {
        let ids = effectiveSelectedIDs
        let urls: [URL] = viewModel.videos.compactMap { item in
            guard ids.contains(item.id) else { return nil }
            if case .exported(let outURL) = item.status, FileManager.default.fileExists(atPath: outURL.path) {
                return outURL
            }
            return item.url
        }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func startBatchExport() {
        guard !viewModel.videos.isEmpty, !viewModel.isRendering, !viewModel.isExporting else { return }
        showExportModal = true

        Task {
            await viewModel.startRendering()

            let exportedURLs: [URL] = viewModel.videos.compactMap { item in
                if case .exported(let url) = item.status { return url }
                return nil
            }

            let hasFailures = viewModel.videos.contains { item in
                if case .failed = item.status { return true }
                return false
            }

            if !exportedURLs.isEmpty {
                if UserDefaults.standard.bool(forKey: ExportPreferenceStore.openInPreviewKey) {
                    for url in exportedURLs {
                        NSWorkspace.shared.open(url)
                    }
                }
                if UserDefaults.standard.bool(forKey: ExportPreferenceStore.revealInFinderKey) {
                    NSWorkspace.shared.activateFileViewerSelecting(exportedURLs)
                }
                if UserDefaults.standard.bool(forKey: ExportPreferenceStore.removeAfterExportKey) {
                    selectedVideoIDs.removeAll()
                    viewModel.clearAll()
                }
            }

            if !hasFailures {
                try? await Task.sleep(nanoseconds: 650_000_000)
                showExportModal = false
            }
        }
    }

    private var totalDurationFormatted: String {
        guard !viewModel.videos.isEmpty else { return "00:00" }
        let total = Int(viewModel.videos.reduce(0.0) { $0 + max(0, $1.duration) }.rounded())
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 {
            return String(format: "%02d:%02d:%02d", h, m, s)
        }
        return String(format: "%02d:%02d", m, s)
    }

    private func headerCell(_ title: String, width: CGFloat?) -> some View {
        Group {
            if let width {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(width: width, alignment: .leading)
            } else {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var headerDivider: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.22))
            .frame(width: 1, height: 16)
    }

    private func footerActionButton(_ icon: String, help: String, disabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 12, weight: .medium))
                .frame(width: 34, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Color.secondary.opacity(0.35) : Color.primary.opacity(0.8))
        .disabled(disabled)
        .help(help)
    }

    private var footerDivider: some View {
        Rectangle()
            .fill(Color.secondary.opacity(0.22))
            .frame(width: 1, height: 14)
    }
}

@MainActor
private struct TopToolbarIconLabelButton: View {
    let title: String
    let systemImage: String
    let isDisabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: systemImage)
                    .font(.system(size: 13, weight: .semibold))
                    .frame(height: 15)
                Text(title)
                    .font(.system(size: 10))
                    .fixedSize()
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(isDisabled ? Color.secondary.opacity(0.4) : Color.primary.opacity(0.85))
        .disabled(isDisabled)
    }
}

@MainActor
private struct VideoTableRowContent: View {
    @ObservedObject var item: VideoItem
    @ObservedObject var settings: AppSettings
    @ObservedObject var thumbStore: VideoCoverThumbnailStore
    let formattedDuration: String

    var body: some View {
        HStack(spacing: 0) {
            // 1. 缩略图
            ZStack {
                Rectangle()
                    .fill(Color.black.opacity(0.85))
                if let img = thumbStore.thumbnail(for: item.url) ?? item.previewImage {
                    Image(nsImage: img)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .foregroundStyle(.white.opacity(0.55))
                }
            }
            .frame(width: 68, height: 44)
            .clipped()
            .cornerRadius(3)
            .padding(.horizontal, 7)
            .frame(width: 82)

            // 2. 标题
            VStack(alignment: .leading, spacing: 2) {
                Text(item.fileName)
                    .font(.system(size: 12))
                    .lineLimit(1)
                    .truncationMode(.middle)

                if case .exported = item.status {
                    Text("已导出")
                        .font(.system(size: 10))
                        .foregroundStyle(.green)
                } else if case .failed(let message) = item.status {
                    Text(message)
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, alignment: .leading)

            // 3. 网格
            Text("\(settings.rows) * \(settings.columns)")
                .font(.system(size: 12, design: .monospaced))
                .frame(width: 54, alignment: .center)

            // 4. 预览
            MiniRowGridIcon(rows: settings.rows, columns: settings.columns)
                .frame(width: 60, height: 38)
                .frame(width: 76, alignment: .center)

            // 5. 细节
            VStack(alignment: .leading, spacing: 2) {
                Text(resolutionLine)
                Text(bitrateLine)
                Text("Duration: \(formattedDuration)")
            }
            .font(.system(size: 10.5))
            .opacity(0.85)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .frame(width: 150, alignment: .leading)
        }
        .frame(height: 58)
        .onAppear {
            thumbStore.prepareIfNeeded(for: item)
        }
    }

    private var resolutionLine: String {
        let w = Int(item.resolution.width.rounded())
        let h = Int(item.resolution.height.rounded())
        guard w > 0, h > 0 else { return "分辨率: 读取中..." }
        return "分辨率: \(w)*\(h)"
    }

    private var bitrateLine: String {
        let bps: Double
        if item.bitrateBitsPerSecond > 0 {
            bps = Double(item.bitrateBitsPerSecond)
        } else if item.duration > 0 && item.fileSize > 0 {
            bps = (Double(item.fileSize) * 8.0) / item.duration
        } else {
            return "数据速率: --"
        }
        return String(format: "数据速率: %.1fKbps", bps / 1000.0)
    }
}

@MainActor
private struct MiniRowGridIcon: View {
    let rows: Int
    let columns: Int

    var body: some View {
        let displayRows = min(max(1, rows), 5)
        let displayCols = min(max(1, columns), 6)

        VStack(spacing: 1) {
            Rectangle()
                .fill(Color.gray.opacity(0.62))
                .frame(height: 6)

            VStack(spacing: 1) {
                ForEach(0..<displayRows, id: \.self) { _ in
                    HStack(spacing: 1) {
                        ForEach(0..<displayCols, id: \.self) { _ in
                            Rectangle()
                                .fill(Color.gray.opacity(0.82))
                        }
                    }
                }
            }
        }
        .padding(1.5)
        .background(Color.secondary.opacity(0.2))
        .cornerRadius(2)
    }
}

@MainActor
private struct ExportBatchProgressModal: View {
    @ObservedObject var viewModel: AppViewModel
    @ObservedObject var settings: AppSettings
    @ObservedObject var thumbStore: VideoCoverThumbnailStore
    let onClose: () -> Void

    var body: some View {
        let framesPerVideo = max(1, settings.rows * settings.columns)
        let totalFrames = max(1, viewModel.videos.count * framesPerVideo)
        let completedFrames = computedCompletedFrames(framesPerVideo: framesPerVideo)
        let isRunning = viewModel.isRendering || viewModel.isExporting

        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(viewModel.videos) { item in
                        ExportModalRow(
                            item: item,
                            thumb: thumbStore.thumbnail(for: item.url) ?? item.previewImage,
                            framesPerVideo: framesPerVideo
                        )
                        Divider()
                    }
                }
            }
            .frame(height: 300)

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                ProgressView(value: Double(min(completedFrames, totalFrames)), total: Double(totalFrames))
                    .progressViewStyle(.linear)

                HStack {
                    Text(isRunning
                         ? "正在创建缩略图 ... \(completedFrames) / \(totalFrames)"
                         : "导出已完成（\(completedFrames) / \(totalFrames)）")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Spacer()

                    Button(isRunning ? "后台运行" : "关闭") {
                        onClose()
                    }
                    .frame(width: 84)
                }
            }
            .padding(16)
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .frame(width: 500)
        .background(Color(nsColor: .textBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.28), radius: 18, y: 8)
    }

    private func computedCompletedFrames(framesPerVideo: Int) -> Int {
        var sum = 0
        for item in viewModel.videos {
            switch item.status {
            case .exported, .failed:
                sum += framesPerVideo
            case .generating, .exporting:
                sum += max(1, framesPerVideo / 2)
            default:
                break
            }
        }
        return sum
    }
}

@MainActor
private struct ExportModalRow: View {
    @ObservedObject var item: VideoItem
    let thumb: NSImage?
    let framesPerVideo: Int

    var body: some View {
        let isActive: Bool = {
            if case .generating = item.status { return true }
            if case .exporting = item.status { return true }
            return false
        }()

        HStack(spacing: 12) {
            ZStack {
                Rectangle().fill(Color.black.opacity(0.85))
                if let thumb {
                    Image(nsImage: thumb)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "film")
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            .frame(width: 58, height: 38)
            .clipped()
            .cornerRadius(3)

            VStack(alignment: .leading, spacing: 6) {
                Text(item.fileName)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isActive ? Color.white : Color.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                ProgressView(value: rowProgressValue, total: 1.0)
                    .progressViewStyle(.linear)
                    .tint(isActive ? .white : .accentColor)

                Text(rowStatusText)
                    .font(.system(size: 11))
                    .foregroundStyle(isActive ? Color.white.opacity(0.92) : rowSecondaryColor)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(isActive ? Color.accentColor : Color.clear)
    }

    private var rowProgressValue: Double {
        switch item.status {
        case .exported, .failed: return 1.0
        case .generating, .exporting: return 0.65
        default: return 0.04
        }
    }

    private var rowStatusText: String {
        switch item.status {
        case .exported:
            return "完成"
        case .generating, .exporting:
            return "正在创建缩略图 ... \(framesPerVideo)"
        case .failed(let msg):
            return "失败：\(msg)"
        default:
            return "等待中..."
        }
    }

    private var rowSecondaryColor: Color {
        if case .failed = item.status { return .red }
        return .secondary
    }
}
