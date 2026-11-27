import AppKit
import SwiftUI

@MainActor
struct SettingsView: View {
    @ObservedObject var settings: AppSettings
    let backgroundColor: Binding<Color>
    let metadataTextColor: Binding<Color>
    @Environment(\.dismiss) private var dismiss

    @AppStorage(ExportPreferenceStore.sameAsSourceKey) private var sameAsSource = true
    @AppStorage(ExportPreferenceStore.customOutputPathKey) private var customOutputPath = ""
    @AppStorage(ExportPreferenceStore.appendGridSizeKey) private var appendGridSizeToName = true
    @AppStorage(ExportPreferenceStore.openInPreviewKey) private var openInPreviewAfterExport = false
    @AppStorage(ExportPreferenceStore.revealInFinderKey) private var revealInFinderAfterExport = false
    @AppStorage(ExportPreferenceStore.removeAfterExportKey) private var removeAfterExport = false

    @State private var showAdvancedFontSizes = false

    var body: some View {
        VStack(spacing: 0) {
            // Top Preference Header Bar
            HStack {
                Text("通用设置")
                    .font(.headline)
                Spacer()
                VStack(spacing: 3) {
                    Image(systemName: "gearshape.fill")
                        .font(.system(size: 18))
                        .foregroundStyle(Color.accentColor)
                    Text("通用设置")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: 8)
                        .fill(Color.accentColor.opacity(0.12))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.accentColor.opacity(0.45), lineWidth: 1)
                )
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
            .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    // Section 1: 输出设置
                    VStack(alignment: .leading, spacing: 8) {
                        Text("输出设置")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 14) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("导出目录：")
                                    .fontWeight(.medium)

                                Toggle("与源文件相同", isOn: $sameAsSource)

                                HStack(spacing: 8) {
                                    TextField(
                                        "默认保存到每个视频所在的原文件夹",
                                        text: Binding(
                                            get: {
                                                customOutputPath.isEmpty
                                                    ? (FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?.path ?? "")
                                                    : customOutputPath
                                            },
                                            set: { customOutputPath = $0 }
                                        )
                                    )
                                    .textFieldStyle(.roundedBorder)
                                    .disabled(sameAsSource)

                                    Button("打开") {
                                        openCustomDirectory()
                                    }
                                    .disabled(sameAsSource)

                                    Button("浏览...") {
                                        chooseCustomDirectory()
                                    }
                                    .disabled(sameAsSource)
                                }
                            }

                            Divider()

                            HStack {
                                Text("最大同时导出任务数：")
                                    .frame(width: 170, alignment: .leading)
                                Picker("", selection: $settings.renderConcurrency) {
                                    Text("1").tag(1)
                                    Text("2").tag(2)
                                    Text("3").tag(3)
                                    Text("最优 (4)").tag(4)
                                    Text("5").tag(5)
                                    Text("6").tag(6)
                                    Text("7").tag(7)
                                    Text("8").tag(8)
                                }
                                .labelsHidden()
                                .frame(width: 160)
                                Spacer()
                            }

                            Divider()

                            HStack {
                                Text("输出格式：")
                                    .frame(width: 170, alignment: .leading)
                                Picker("", selection: $settings.exportFormat) {
                                    ForEach(ExportFormat.allCases) { format in
                                        Text(format.displayName).tag(format)
                                    }
                                }
                                .labelsHidden()
                                .frame(width: 160)
                                Spacer()
                            }

                            Divider()

                            Toggle("将网格大小附加到输出文件名（例如 _grid_\(settings.rows)x\(settings.columns)）。", isOn: $appendGridSizeToName)

                            Toggle("同时单独导出每一帧原始分辨率图片到同目录文件夹。", isOn: $settings.exportSeparateThumbnails)
                        }
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.secondary.opacity(0.06))
                        )
                    }

                    // Section 2: 任务完成后
                    VStack(alignment: .leading, spacing: 8) {
                        Text("任务完成后")
                            .font(.subheadline)
                            .fontWeight(.semibold)
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: 10) {
                            Toggle("在预览中打开缩略图。", isOn: $openInPreviewAfterExport)
                            Toggle("在 Finder 中显示。", isOn: $revealInFinderAfterExport)
                            Toggle("删除库中的文件。", isOn: $removeAfterExport)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(16)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(Color.secondary.opacity(0.06))
                        )
                    }

                    // Section 3: 高级字号微调
                    DisclosureGroup("高级：各字段字体大小（像素）", isExpanded: $showAdvancedFontSizes) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 24) {
                                compactFontRow("文件名", text: $settings.fileNameFontSizeText, defaultVal: Int(AppSettings.defaultFileNameFontSize))
                                compactFontRow("时长", text: $settings.durationFontSizeText, defaultVal: Int(AppSettings.defaultDurationFontSize))
                            }
                            HStack(spacing: 24) {
                                compactFontRow("文件大小", text: $settings.fileSizeFontSizeText, defaultVal: Int(AppSettings.defaultFileSizeFontSize))
                                compactFontRow("分辨率", text: $settings.resolutionFontSizeText, defaultVal: Int(AppSettings.defaultResolutionFontSize))
                            }
                            HStack(spacing: 24) {
                                compactFontRow("比特率", text: $settings.bitrateFontSizeText, defaultVal: Int(AppSettings.defaultBitrateFontSize))
                                compactFontRow("视频编码", text: $settings.videoCodecFontSizeText, defaultVal: Int(AppSettings.defaultVideoCodecFontSize))
                            }
                            HStack(spacing: 24) {
                                compactFontRow("音频编码", text: $settings.audioCodecFontSizeText, defaultVal: Int(AppSettings.defaultAudioCodecFontSize))
                                compactFontRow("时间戳", text: $settings.timestampFontSizeText, defaultVal: Int(AppSettings.defaultTimestampFontSize))
                            }
                        }
                        .padding(.top, 10)
                    }
                    .padding(14)
                    .background(
                        RoundedRectangle(cornerRadius: 10)
                            .fill(Color.secondary.opacity(0.06))
                    )
                }
                .padding(22)
            }

            Divider()

            HStack {
                Spacer()
                Button("完成") {
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .controlSize(.large)
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 12)
        }
        .frame(width: 600, height: 560)
    }

    private func compactFontRow(_ label: String, text: Binding<String>, defaultVal: Int) -> some View {
        HStack {
            Text("\(label)：")
                .frame(width: 72, alignment: .leading)
            TextField("\(defaultVal) px", text: text)
                .textFieldStyle(.roundedBorder)
                .frame(width: 76)
        }
    }

    private func chooseCustomDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        if panel.runModal() == .OK, let url = panel.url {
            customOutputPath = url.path
        }
    }

    private func openCustomDirectory() {
        let targetPath = customOutputPath.isEmpty
            ? (FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first?.path ?? "")
            : customOutputPath
        guard !targetPath.isEmpty else { return }
        NSWorkspace.shared.open(URL(fileURLWithPath: targetPath, isDirectory: true))
    }
}
