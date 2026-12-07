import RealityKit
import SwiftUI
import UniformTypeIdentifiers
import VRMRealityKit

struct ContentView: View {
    @State private var viewModel = VRMViewerViewModel()
    @State private var showControls = false
    @State private var showFileImporter = false

    @State private var dragStartYaw: Float?
    @State private var dragStartPitch: Float?
    @State private var pinchStartDistance: Float?

    private static let vrmContentTypes: [UTType] = {
        var types: [UTType] = []
        if let vrm = UTType(filenameExtension: "vrm") {
            types.append(vrm)
        }
        types.append(.data)
        return types
    }()

    var body: some View {
        NavigationStack {
            ZStack {
                LinearGradient(
                    colors: [
                        Color(red: 0.12, green: 0.14, blue: 0.20),
                        Color(red: 0.07, green: 0.08, blue: 0.12),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .ignoresSafeArea()

                RealityView { content in
                    #if os(iOS)
                    content.camera = .virtual
                    #endif
                    content.add(viewModel.sceneRoot)
                    content.add(viewModel.cameraEntity)
                } update: { _ in
                    viewModel.updateCameraTransform()
                }
                .gesture(orbitGesture)
                .simultaneousGesture(zoomGesture)
                .ignoresSafeArea()

                if viewModel.isLoading {
                    ProgressView("Loading \(viewModel.currentSourceName)…")
                        .padding(16)
                        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 12))
                }

                if let errorMessage = viewModel.errorMessage {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.largeTitle)
                            .foregroundStyle(.yellow)
                        Text("Failed to load VRM")
                            .font(.headline)
                        Text(errorMessage)
                            .font(.caption)
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                        Button("Retry Sample") {
                            Task { await viewModel.loadBundledSample() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(20)
                    .frame(maxWidth: 320)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let vrm = viewModel.vrm {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vrm.meta.name)
                            .font(.caption.bold())
                        if !vrm.meta.authors.isEmpty {
                            Text("by \(vrm.meta.authors.joined(separator: ", "))")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                    .padding()
                }
            }
            .navigationTitle("VRMRealityKit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        showFileImporter = true
                    } label: {
                        Label("Open VRM", systemImage: "folder")
                    }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        viewModel.resetCamera()
                    } label: {
                        Label("Reset Camera", systemImage: "camera.metering.center.weighted")
                    }
                    Button {
                        showControls = true
                    } label: {
                        Label("Controls", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .sheet(isPresented: $showControls) {
                ControlsSheetView(viewModel: viewModel)
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            }
            .fileImporter(
                isPresented: $showFileImporter,
                allowedContentTypes: Self.vrmContentTypes,
                allowsMultipleSelection: false
            ) { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else { return }
                    Task { await viewModel.loadImportedFile(from: url) }
                case .failure(let error):
                    print("File import failed: \(error)")
                }
            }
            .task {
                if viewModel.avatar == nil {
                    await viewModel.loadBundledSample()
                }
            }
        }
    }

    private var orbitGesture: some Gesture {
        DragGesture()
            .onChanged { value in
                if dragStartYaw == nil {
                    dragStartYaw = viewModel.cameraYaw
                    dragStartPitch = viewModel.cameraPitch
                }
                let startYaw = dragStartYaw ?? 0
                let startPitch = dragStartPitch ?? 0
                viewModel.cameraYaw = startYaw - Float(value.translation.width) * 0.01
                viewModel.cameraPitch = min(max(startPitch + Float(value.translation.height) * 0.01, -1.2), 1.2)
                viewModel.updateCameraTransform()
            }
            .onEnded { _ in
                dragStartYaw = nil
                dragStartPitch = nil
            }
    }

    private var zoomGesture: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                if pinchStartDistance == nil {
                    pinchStartDistance = viewModel.cameraDistance
                }
                let start = pinchStartDistance ?? 2.4
                let scale = max(Float(value.magnification), 0.2)
                viewModel.cameraDistance = min(max(start / scale, 0.6), 6.0)
                viewModel.updateCameraTransform()
            }
            .onEnded { _ in
                pinchStartDistance = nil
            }
    }
}

private struct ControlsSheetView: View {
    @Bindable var viewModel: VRMViewerViewModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Pose & Camera") {
                    Picker("Demo Pose", selection: $viewModel.demoPose) {
                        ForEach(DemoPose.allCases) { pose in
                            Text(pose.rawValue).tag(pose)
                        }
                    }
                    .pickerStyle(.segmented)

                    VStack(alignment: .leading) {
                        Text("Camera Height: \(viewModel.cameraTargetY, specifier: "%.2f") m")
                            .font(.caption)
                        Slider(value: $viewModel.cameraTargetY, in: 0.2...1.8)
                            .onChange(of: viewModel.cameraTargetY) {
                                viewModel.updateCameraTransform()
                            }
                    }

                    Picker("View Mode", selection: $viewModel.viewMode) {
                        Text("Third Person").tag(VRMComponent.ViewMode.thirdPerson)
                        Text("First Person").tag(VRMComponent.ViewMode.firstPerson)
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    ForEach(VRMViewerViewModel.editableExpressions, id: \.self) { preset in
                        let binding = Binding<Float>(
                            get: { viewModel.expressionWeights[preset] ?? 0 },
                            set: { viewModel.setExpression(preset, weight: $0) }
                        )
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(preset.rawValue)
                                    .font(.subheadline)
                                Spacer()
                                Text(String(format: "%.2f", binding.wrappedValue))
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            Slider(value: binding, in: 0...1)
                        }
                    }
                } header: {
                    HStack {
                        Text("Expressions")
                        Spacer()
                        Button("Reset") {
                            viewModel.resetExpressions()
                        }
                        .font(.caption)
                    }
                }

                Section("LookAt") {
                    Toggle("Enable LookAt", isOn: $viewModel.isLookAtEnabled)
                    if viewModel.isLookAtEnabled {
                        VStack(alignment: .leading) {
                            Text("Yaw: \(Int(viewModel.lookAtYaw))°")
                                .font(.caption)
                            Slider(value: $viewModel.lookAtYaw, in: -45...45)
                        }
                        VStack(alignment: .leading) {
                            Text("Pitch: \(Int(viewModel.lookAtPitch))°")
                                .font(.caption)
                            Slider(value: $viewModel.lookAtPitch, in: -30...30)
                        }
                    }
                }

                Section("SpringBone Physics") {
                    Toggle("Enable SpringBone", isOn: $viewModel.isSpringBoneEnabled)
                    VStack(alignment: .leading) {
                        Text("Wind X: \(viewModel.windX, specifier: "%.2f")")
                            .font(.caption)
                        Slider(value: $viewModel.windX, in: -2.0...2.0)
                    }
                    VStack(alignment: .leading) {
                        Text("Wind Z: \(viewModel.windZ, specifier: "%.2f")")
                            .font(.caption)
                        Slider(value: $viewModel.windZ, in: -2.0...2.0)
                    }
                    Button("Reset SpringBones & Wind") {
                        viewModel.resetSpringBones()
                    }
                }

                Section("Rendering (Reloads Model)") {
                    Picker("Material Mode", selection: $viewModel.materialMode) {
                        Text("Automatic (MToon)").tag(VRMConfiguration.MaterialMode.automatic)
                        Text("Standard (PBR)").tag(VRMConfiguration.MaterialMode.standardOnly)
                    }
                    Toggle("Enable MToon Outline", isOn: $viewModel.isOutlineEnabled)
                    Button("Apply Rendering Options") {
                        Task { await viewModel.reloadWithCurrentOptions() }
                    }
                }

                if let vrm = viewModel.vrm {
                    Section("Model Info & License") {
                        LabeledContent("Name", value: vrm.meta.name)
                        LabeledContent("Format", value: viewModel.versionLabel)
                        if !vrm.meta.authors.isEmpty {
                            LabeledContent("Authors", value: vrm.meta.authors.joined(separator: ", "))
                        }
                        if let copyright = vrm.meta.copyrightInformation, !copyright.isEmpty {
                            LabeledContent("Copyright", value: copyright)
                        }
                        if let licenseString = vrm.meta.licenseURL, let licenseURL = URL(string: licenseString) {
                            Link("License: \(licenseString)", destination: licenseURL)
                        }
                    }
                }
            }
            .navigationTitle("VRM Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
