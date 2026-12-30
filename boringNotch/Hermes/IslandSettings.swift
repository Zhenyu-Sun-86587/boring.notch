import AppKit
import SwiftUI
import IslandCore

extension Notification.Name {
    static let islandConfigurationChanged = Notification.Name("islandConfigurationChanged")
    static let islandLocked = Notification.Name("islandLocked")
}

enum IslandSettings {
    static func string(_ key: String) -> String { UserDefaults.standard.string(forKey: "island." + key) ?? "" }
    static func hermes() throws -> HermesConfiguration {
        let endpoint = try ServiceURL.parse(string("hermesURL"))
        let model = string("model").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty else { throw IslandError.configuration("请先在设置中填写 Hermes 模型名称。") }
        let configuration = HermesConfiguration(endpoint: endpoint, model: model, apiKey: string("hermesKey"),
            accessClientID: string("hermesAccessID"), accessClientSecret: string("hermesAccessSecret"),
            extraHeaders: try customHeaders())
        _ = try HermesRequestHeaders.validated(apiKey: configuration.apiKey,
            accessClientID: configuration.accessClientID, accessClientSecret: configuration.accessClientSecret,
            extra: configuration.extraHeaders)
        return configuration
    }
    static func customHeaders() throws -> [HermesHeader] {
        let saved = string("hermesHeaders")
        guard !saved.isEmpty else { return [] }
        guard let data = saved.data(using: .utf8), let headers = try? JSONDecoder().decode([HermesHeader].self, from: data) else {
            throw IslandError.configuration("无法读取自定义请求头，请重新配置。")
        }
        return headers
    }
}

private struct EditableHermesHeader: Identifiable {
    let id = UUID()
    var name = ""
    var value = ""
    init(name: String = "", value: String = "") { self.name = name; self.value = value }
}

struct IslandSettingsView: View {
    @State private var hermesURL = IslandSettings.string("hermesURL")
    @State private var model = IslandSettings.string("model")
    @State private var hermesKey = ""
    @State private var accessID = IslandSettings.string("hermesAccessID")
    @State private var accessSecret = ""
    @State private var extraHeaders: [EditableHermesHeader] = []
    @State private var message: String?
    @ObservedObject private var surface = SurfaceAccess.shared

    var body: some View {
        Form {
            Section("连接") {
                TextField("接口地址", text: $hermesURL, prompt: Text("https://host/v1/chat/completions"))
                TextField("模型", text: $model)
                SecureField("API 密钥", text: $hermesKey)
            }
            Section("Cloudflare Access 认证") {
                TextField("客户端 ID", text: $accessID)
                SecureField("客户端密钥", text: $accessSecret)
            }
            Section("自定义请求头") {
                ForEach($extraHeaders) { $header in
                    HStack {
                        TextField("请求头名称", text: $header.name)
                        SecureField("值", text: $header.value)
                        Button { let id = header.id; extraHeaders.removeAll { $0.id == id } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless).help("移除请求头")
                    }
                }
                Button("添加请求头", systemImage: "plus") { extraHeaders.append(EditableHermesHeader()) }
                    .disabled(extraHeaders.count >= 32)
            }
            Section {
                Button("保存配置") { save() }
                if let message { Text(message).font(.caption).foregroundStyle(.secondary).textSelection(.enabled) }
            }
            Section("本地便签") {
                LabeledContent("Markdown 文件") {
                    HStack(spacing: 8) {
                        if surface.hasFile {
                            Text(surface.fileName).lineLimit(1).truncationMode(.middle).help(surface.filePath)
                            Button { surface.clearSelection() } label: { Image(systemName: "xmark.circle") }
                                .buttonStyle(.borderless).help("移除文件")
                        }
                        Button(surface.hasFile ? "更换…" : "选择文件…") { surface.chooseFile() }
                    }
                }
                if let error = surface.errorMessage { Text(error).font(.caption).foregroundStyle(.red) }
            }
            Section("展开尺寸") {
                HermesWidthControls()
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Hermes")
        .onAppear {
            hermesKey = IslandSettings.string("hermesKey")
            accessSecret = IslandSettings.string("hermesAccessSecret")
            extraHeaders = (try? IslandSettings.customHeaders()).map { $0.map { EditableHermesHeader(name: $0.name, value: $0.value) } } ?? []
        }
    }
    private func save() {
        do {
            if !hermesURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { _ = try ServiceURL.parse(hermesURL) }
            let headers = extraHeaders.filter { !$0.name.isEmpty || !$0.value.isEmpty }
                .map { HermesHeader(name: $0.name, value: $0.value) }
            _ = try HermesRequestHeaders.validated(apiKey: hermesKey, accessClientID: accessID,
                accessClientSecret: accessSecret, extra: headers)
            let headerData = try JSONEncoder().encode(headers)
            guard let savedHeaders = String(data: headerData, encoding: .utf8) else {
                throw IslandError.configuration("无法保存自定义请求头。")
            }
            for (key, value) in ["hermesURL": hermesURL, "model": model, "hermesAccessID": accessID,
                                 "hermesKey": hermesKey, "hermesAccessSecret": accessSecret,
                                 "hermesHeaders": headers.isEmpty ? "" : savedHeaders] {
                UserDefaults.standard.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: "island." + key)
            }
            NotificationCenter.default.post(name: .islandConfigurationChanged, object: nil)
            message = "已保存"
        } catch { message = error.localizedDescription }
    }
}

struct HermesWidthControls: View {
    @AppStorage("island.hermesWidth") private var width = 640.0
    @AppStorage("island.hermesWideWidth") private var wideWidth = 920.0

    var body: some View {
        VStack(spacing: 12) {
            widthRow("标准宽度", value: $width, range: 480...1_600)
            widthRow("展宽宽度", value: $wideWidth, range: min(1_600, max(640, width))...1_920)
        }
        .onChange(of: width) { _, value in if wideWidth < value { wideWidth = value } }
    }

    private func widthRow(_ title: LocalizedStringKey, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 12) {
            Text(title).frame(width: 64, alignment: .leading)
            Slider(value: value, in: range, step: 20)
            Text("\(Int(value.wrappedValue))").monospacedDigit().frame(width: 40, alignment: .trailing)
        }
    }
}
