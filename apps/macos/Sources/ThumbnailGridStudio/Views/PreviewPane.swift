import AppKit
import SwiftUI

@MainActor
struct PreviewPane: View {
    private enum InspectorTab: String, CaseIterable, Identifiable {
        case general = "常用"
        case grid = "网格"
        case gridText = "网格文本"
        case metadata = "元数据"

        var id: String { rawValue }
    }

    private enum PreviewMode {
        case renderedOrSchematic
        case forceSchematic
    }

    @ObservedObject var viewModel: AppViewModel
    @ObservedObject private var settings: AppSettings

    @State private var selectedTab: InspectorTab = .general
    @State private var previewMode: PreviewMode = .renderedOrSchematic
    @State private var backgroundHexText = ""
    @State private var metadataHexText = ""

    init(viewModel: AppViewModel) {
        self.viewModel = viewModel
        _settings = ObservedObject(wrappedValue: viewModel.settings)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 1. Upper Preview Canvas
            ZStack {
                Color(nsColor: .underPageBackgroundColor)
                    .opacity(0.55)

                if let item = viewModel.selectedVideo, case .generating = item.status {
                    ProgressView("正在生成预览...")
                } else if previewMode == .renderedOrSchematic, let rendered = viewModel.selectedVideo?.previewImage {
                    Image(nsImage: rendered)
                        .resizable()
                        .scaledToFit()
                        .padding(12)
                        .shadow(color: .black.opacity(0.18), radius: 6, y: 2)
                } else if viewModel.selectedVideo != nil || previewMode == .forceSchematic {
                    LiveGridSchematicPreview(
                        settings: settings,
                        selectedVideo: viewModel.selectedVideo
                    )
                    .padding(14)
                } else {
                    VStack(spacing: 10) {
                        HStack(spacing: 8) {
                            Image(systemName: "film.stack")
                                .font(.system(size: 32, weight: .bold))
                            Text("Thumbnail Grid Studio")
                                .font(.system(size: 24, weight: .semibold, design: .rounded))
                        }
                        .foregroundStyle(.secondary.opacity(0.45))

                        Text("导入或选中左侧视频以预览 \(settings.rows) × \(settings.columns) 缩略图网格")
                            .font(.caption)
                            .foregroundStyle(.secondary.opacity(0.7))
                    }
                }
            }
            .frame(minHeight: 220, maxHeight: .infinity)

            // 2. Middle Timeline & Preview Control Strip
            VStack(spacing: 6) {
                Rectangle()
                    .fill(Color.green.opacity(0.78))
                    .frame(height: 4)
                    .padding(.horizontal, 10)
                    .padding(.top, 6)

                HStack(spacing: 10) {
                    timeReadoutBox(hours: 0, minutes: 0, seconds: 0)

                    Spacer()

                    HStack(spacing: 0) {
                        Button {
                            previewMode = (previewMode == .renderedOrSchematic) ? .forceSchematic : .renderedOrSchematic
                        } label: {
                            Image(systemName: previewMode == .forceSchematic ? "square.grid.3x3.fill" : "eye.fill")
                                .frame(width: 38, height: 22)
                        }
                        .buttonStyle(.bordered)
                        .help("切换成品缩略图 / 网格布局预览")

                        Button {
                            if let url = viewModel.selectedVideo?.url {
                                NSWorkspace.shared.open(url)
                            }
                        } label: {
                            Image(systemName: "play.rectangle")
                                .frame(width: 38, height: 22)
                        }
                        .buttonStyle(.bordered)
                        .disabled(viewModel.selectedVideo == nil)
                        .help("使用系统默认播放器打开原视频")
                    }

                    Spacer()

                    let parts = selectedDurationParts
                    timeReadoutBox(hours: parts.0, minutes: parts.1, seconds: parts.2)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            // 3. Lower Tabbed Inspector
            VStack(spacing: 10) {
                Picker("", selection: $selectedTab) {
                    ForEach(InspectorTab.allCases) { tab in
                        Text(tab.rawValue).tag(tab)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.top, 10)

                ZStack {
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.secondary.opacity(0.07))

                    ScrollView {
                        Group {
                            switch selectedTab {
                            case .general:
                                generalTabContent
                            case .grid:
                                gridTabContent
                            case .gridText:
                                gridTextTabContent
                            case .metadata:
                                metadataTabContent
                            }
                        }
                        .padding(16)
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .padding(.horizontal, 12)
                .frame(minHeight: 205, idealHeight: 235, maxHeight: 270)

                // Preset Bottom Row
                HStack(spacing: 8) {
                    Text("预置：")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Menu {
                        Button("3 × 4 紧凑 (12帧)") { applyPreset(rows: 3, columns: 4) }
                        Button("4 × 4 标准 (16帧)") { applyPreset(rows: 4, columns: 4) }
                        Button("4 × 5 均衡 (20帧)") { applyPreset(rows: 4, columns: 5) }
                        Button("5 × 6 经典 (30帧)") { applyPreset(rows: 5, columns: 6) }
                        Button("6 × 6 密集 (36帧)") { applyPreset(rows: 6, columns: 6) }
                    } label: {
                        HStack {
                            Text(currentPresetLabel)
                                .font(.caption)
                            Spacer()
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.caption2)
                        }
                        .frame(width: 135)
                    }
                    .frame(width: 150)

                    Spacer()

                    Button("应用于所有文件") {
                        viewModel.invalidatePreviews()
                    }
                    .controlSize(.small)
                    .disabled(viewModel.videos.isEmpty)
                }
                .padding(.horizontal, 14)
                .padding(.bottom, 10)
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .onAppear {
            backgroundHexText = settings.backgroundHexCode
            metadataHexText = settings.metadataTextHexCode
        }
        .onChange(of: settings.backgroundRed) { _ in backgroundHexText = settings.backgroundHexCode }
        .onChange(of: settings.backgroundGreen) { _ in backgroundHexText = settings.backgroundHexCode }
        .onChange(of: settings.backgroundBlue) { _ in backgroundHexText = settings.backgroundHexCode }
        .onChange(of: settings.metadataTextRed) { _ in metadataHexText = settings.metadataTextHexCode }
        .onChange(of: settings.metadataTextGreen) { _ in metadataHexText = settings.metadataTextHexCode }
        .onChange(of: settings.metadataTextBlue) { _ in metadataHexText = settings.metadataTextHexCode }
    }

    // MARK: - Tabs

    private var generalTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text("背景颜色：")
                    .frame(width: 90, alignment: .trailing)
                ColorPicker("", selection: viewModel.backgroundColorBinding(), supportsOpacity: false)
                    .labelsHidden()
                TextField("#HEX", text: $backgroundHexText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 78)
                    .onChange(of: backgroundHexText) { newValue in
                        let filtered = String(newValue.uppercased().filter { $0.isHexDigit }.prefix(6))
                        if filtered != newValue { backgroundHexText = filtered }
                        if filtered.count == 6 { _ = settings.updateBackgroundColorHex(filtered) }
                    }
            }

            HStack(spacing: 12) {
                Text("边框宽度：")
                    .frame(width: 90, alignment: .trailing)
                Slider(value: spacingSliderBinding, in: 0...40, step: 1)
                    .frame(width: 150)
                TextField("\(Int(AppSettings.defaultThumbnailSpacing))", text: $settings.thumbnailSpacingText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 52)
            }

            HStack(spacing: 12) {
                Text("输出格式：")
                    .frame(width: 90, alignment: .trailing)
                Picker("", selection: $settings.exportFormat) {
                    ForEach(ExportFormat.allCases) { format in
                        Text(format.displayName).tag(format)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .frame(width: 140)
            }

            HStack(spacing: 12) {
                Spacer().frame(width: 90)
                Toggle("同时单独导出全尺寸单帧图片", isOn: $settings.exportSeparateThumbnails)
            }
        }
    }

    private var gridTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Text("瓷砖网格：")
                    .frame(width: 105, alignment: .trailing)
                HStack(spacing: 4) {
                    Text("\(settings.rows) 行")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                    Stepper("", value: $settings.rows, in: 1...10)
                        .labelsHidden()
                }
                Text("×")
                    .fontWeight(.semibold)
                    .padding(.horizontal, 4)
                HStack(spacing: 4) {
                    Text("\(settings.columns) 列")
                        .monospacedDigit()
                        .frame(width: 42, alignment: .trailing)
                    Stepper("", value: $settings.columns, in: 1...10)
                        .labelsHidden()
                }
            }

            HStack(spacing: 8) {
                Text("网格尺寸 (像素)：")
                    .frame(width: 105, alignment: .trailing)
                TextField("自动", text: $settings.thumbnailWidthText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 62)
                Text("×")
                TextField("自动", text: $settings.thumbnailHeightText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 62)
                Toggle("自动", isOn: autoSizeBinding)
            }

            HStack(spacing: 8) {
                Text("瓷砖背景：")
                    .frame(width: 105, alignment: .trailing)
                ColorPicker("", selection: viewModel.backgroundColorBinding(), supportsOpacity: false)
                    .labelsHidden()
                Text("间隙：")
                    .padding(.leading, 8)
                TextField("\(Int(AppSettings.defaultThumbnailSpacing))", text: $settings.thumbnailSpacingText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
                Text("px")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var gridTextTabContent: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Spacer().frame(width: 85)
                Toggle("时间戳", isOn: $settings.showTimestamp)
            }

            HStack(spacing: 12) {
                Text("文字颜色：")
                    .frame(width: 85, alignment: .trailing)
                ColorPicker("", selection: viewModel.metadataTextColorBinding(), supportsOpacity: false)
                    .labelsHidden()
                TextField("#HEX", text: $metadataHexText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 78)
                    .onChange(of: metadataHexText) { newValue in
                        let filtered = String(newValue.uppercased().filter { $0.isHexDigit }.prefix(6))
                        if filtered != newValue { metadataHexText = filtered }
                        if filtered.count == 6 { _ = settings.updateMetadataTextColorHex(filtered) }
                    }
            }

            HStack(spacing: 12) {
                Text("时间戳字号：")
                    .frame(width: 85, alignment: .trailing)
                TextField("\(Int(AppSettings.defaultTimestampFontSize)) px", text: $settings.timestampFontSizeText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 90)
                Text("（留空为自动）")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            HStack(spacing: 12) {
                Text("位置：")
                    .frame(width: 85, alignment: .trailing)
                Text("缩略图右下角")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var metadataTabContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            LazyVGrid(
                columns: [
                    GridItem(.flexible(minimum: 95), alignment: .leading),
                    GridItem(.flexible(minimum: 95), alignment: .leading),
                    GridItem(.flexible(minimum: 95), alignment: .leading)
                ],
                alignment: .leading,
                spacing: 10
            ) {
                Toggle("文件名", isOn: $settings.showFileName)
                Toggle("文件大小", isOn: $settings.showFileSize)
                Toggle("清晰度", isOn: $settings.showResolution)
                Toggle("时长", isOn: $settings.showDuration)
                Toggle("视频编码", isOn: $settings.showVideoCodec)
                Toggle("音频编码", isOn: $settings.showAudioCodec)
                Toggle("比特率", isOn: $settings.showBitrate)
                Toggle("时间戳", isOn: $settings.showTimestamp)
            }

            HStack(spacing: 10) {
                Button("全选") {
                    setAllMetadata(true)
                }
                .controlSize(.small)

                Button("取消全选") {
                    setAllMetadata(false)
                }
                .controlSize(.small)
            }
            .padding(.top, 2)

            Divider()

            HStack(spacing: 12) {
                Text("文字颜色：")
                ColorPicker("", selection: viewModel.metadataTextColorBinding(), supportsOpacity: false)
                    .labelsHidden()
                Text("标题字号：")
                    .padding(.leading, 6)
                TextField("\(Int(AppSettings.defaultFileNameFontSize))", text: $settings.fileNameFontSizeText)
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 56)
            }
        }
    }

    // MARK: - Helpers

    private var spacingSliderBinding: Binding<Double> {
        Binding<Double>(
            get: {
                Double(settings.thumbnailSpacingText.trimmingCharacters(in: .whitespaces)) ?? Double(AppSettings.defaultThumbnailSpacing)
            },
            set: { newValue in
                settings.thumbnailSpacingText = "\(Int(newValue.rounded()))"
            }
        )
    }

    private var autoSizeBinding: Binding<Bool> {
        Binding<Bool>(
            get: {
                settings.thumbnailWidthText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                settings.thumbnailHeightText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            },
            set: { isAuto in
                if isAuto {
                    settings.thumbnailWidthText = ""
                    settings.thumbnailHeightText = ""
                } else {
                    settings.thumbnailWidthText = "\(Int(AppSettings.defaultThumbnailWidth))"
                    settings.thumbnailHeightText = "\(Int(AppSettings.defaultThumbnailHeight))"
                }
            }
        )
    }

    private var selectedDurationParts: (Int, Int, Int) {
        guard let sec = viewModel.selectedVideo?.duration, sec > 0 else { return (0, 0, 0) }
        let total = Int(sec.rounded())
        return (total / 3600, (total % 3600) / 60, total % 60)
    }

    private var currentPresetLabel: String {
        switch (settings.rows, settings.columns) {
        case (3, 4): return "3 × 4 紧凑"
        case (4, 4): return "4 × 4 标准"
        case (4, 5): return "4 × 5 均衡"
        case (5, 6): return "5 × 6 经典"
        case (6, 6): return "6 × 6 密集"
        default: return "自定义 (\(settings.rows)×\(settings.columns))"
        }
    }

    private func applyPreset(rows: Int, columns: Int) {
        settings.rows = rows
        settings.columns = columns
    }

    private func setAllMetadata(_ enabled: Bool) {
        settings.showFileName = enabled
        settings.showFileSize = enabled
        settings.showResolution = enabled
        settings.showDuration = enabled
        settings.showVideoCodec = enabled
        settings.showAudioCodec = enabled
        settings.showBitrate = enabled
        settings.showTimestamp = enabled
    }

    private func timeReadoutBox(hours: Int, minutes: Int, seconds: Int) -> some View {
        HStack(spacing: 3) {
            singleTimeCell(hours)
            Text(":").font(.caption2).foregroundStyle(.secondary)
            singleTimeCell(minutes)
            Text(":").font(.caption2).foregroundStyle(.secondary)
            singleTimeCell(seconds)
        }
    }

    private func singleTimeCell(_ val: Int) -> some View {
        Text(String(format: "%02d", val))
            .font(.system(size: 11, design: .monospaced))
            .frame(width: 24, height: 20)
            .background(
                RoundedRectangle(cornerRadius: 3)
                    .fill(Color(nsColor: .textBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 3)
                    .stroke(Color.secondary.opacity(0.25), lineWidth: 0.8)
            )
    }
}

@MainActor
private struct LiveGridSchematicPreview: View {
    @ObservedObject var settings: AppSettings
    let selectedVideo: VideoItem?

    var body: some View {
        let bgColor = Color(
            red: settings.backgroundRed,
            green: settings.backgroundGreen,
            blue: settings.backgroundBlue
        )
        let textColor = Color(
            red: settings.metadataTextRed,
            green: settings.metadataTextGreen,
            blue: settings.metadataTextBlue
        )
        let rawSpacing = Double(settings.thumbnailSpacingText.trimmingCharacters(in: .whitespaces)) ?? Double(AppSettings.defaultThumbnailSpacing)
        let visualSpacing = CGFloat(min(12, max(1, rawSpacing * 0.35)))

        VStack(alignment: .leading, spacing: visualSpacing) {
            if hasAnyMetadataHeader {
                VStack(alignment: .leading, spacing: 2) {
                    if settings.showFileName {
                        Text(selectedVideo?.fileName ?? "示例视频文件.mp4")
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                    }
                    HStack(spacing: 10) {
                        if settings.showResolution { Text("1920×1080") }
                        if settings.showDuration { Text("00:24:30") }
                        if settings.showFileSize { Text("1.2 GB") }
                        if settings.showVideoCodec { Text("HEVC") }
                    }
                    .font(.system(size: 9))
                    .opacity(0.85)
                }
                .foregroundStyle(textColor)
                .padding(.horizontal, 4)
                .padding(.bottom, 2)
            }

            VStack(spacing: visualSpacing) {
                ForEach(0..<max(1, settings.rows), id: \.self) { _ in
                    HStack(spacing: visualSpacing) {
                        ForEach(0..<max(1, settings.columns), id: \.self) { _ in
                            ZStack(alignment: .bottomTrailing) {
                                Rectangle()
                                    .fill(Color.gray.opacity(0.75))
                                    .overlay {
                                        Image(systemName: "photo")
                                            .font(.system(size: 12))
                                            .foregroundStyle(.black.opacity(0.65))
                                    }

                                if settings.showTimestamp {
                                    Text("00:05")
                                        .font(.system(size: 7, design: .monospaced))
                                        .foregroundStyle(.white.opacity(0.9))
                                        .padding(.horizontal, 2)
                                        .background(Color.black.opacity(0.45))
                                        .padding(2)
                                }
                            }
                            .aspectRatio(16.0 / 9.0, contentMode: .fit)
                        }
                    }
                }
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 6)
                .fill(bgColor)
                .shadow(color: .black.opacity(0.16), radius: 5, y: 2)
        )
    }

    private var hasAnyMetadataHeader: Bool {
        settings.showFileName || settings.showDuration || settings.showFileSize ||
        settings.showResolution || settings.showBitrate || settings.showVideoCodec || settings.showAudioCodec
    }
}
