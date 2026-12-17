import RealityKit
import SwiftUI
import UniformTypeIdentifiers
import VRMCore
import VRMCore_SwiftUI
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
                            Task { await viewModel.loadBundledSample(viewModel.selectedSample ?? .seedSan) }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .padding(20)
                    .frame(maxWidth: 320)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
                }
            }
            .overlay(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 8) {
                    if let vrm = viewModel.vrm {
                        HStack(alignment: .center, spacing: 8) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(vrm.meta.name)
                                    .font(.caption.bold())
                                Text(viewModel.diagnosticsSummary)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if !vrm.meta.authors.isEmpty {
                                Text(vrm.meta.authors.joined(separator: ", "))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }

                    // Row 1: Camera presets & live motion toggles
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(CameraPreset.allCases) { preset in
                                Button(preset.rawValue) {
                                    viewModel.applyCameraPreset(preset)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }

                            Divider()
                                .frame(height: 18)

                            Toggle("VRIK", isOn: $viewModel.isVRIKEnabled)
                                .toggleStyle(.button)
                                .controlSize(.mini)
                            Toggle("Idle", isOn: $viewModel.isAutoIdleEnabled)
                                .toggleStyle(.button)
                                .controlSize(.mini)
                            Toggle("Blink", isOn: $viewModel.isAutoBlinkEnabled)
                                .toggleStyle(.button)
                                .controlSize(.mini)
                            Toggle("Wind", isOn: $viewModel.isWindGustEnabled)
                                .toggleStyle(.button)
                                .controlSize(.mini)
                            Toggle("Light", isOn: $viewModel.isAutoOrbitLightEnabled)
                                .toggleStyle(.button)
                                .controlSize(.mini)
                        }
                    }

                    // Row 2: Quick expressions & poses
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 6) {
                            ForEach(VRMViewerViewModel.quickEmotions, id: \.self) { emotion in
                                Button {
                                    viewModel.selectQuickEmotion(emotion)
                                } label: {
                                    Text(emotion.rawValue.capitalized)
                                }
                                .buttonStyle(.bordered)
                                .tint(viewModel.activeQuickEmotion == emotion ? .accentColor : .secondary)
                                .controlSize(.mini)
                            }

                            Divider()
                                .frame(height: 18)

                            ForEach(DemoPose.allCases) { pose in
                                Button(pose.rawValue) {
                                    viewModel.demoPose = pose
                                }
                                .buttonStyle(.bordered)
                                .tint(viewModel.demoPose == pose ? .indigo : .secondary)
                                .controlSize(.mini)
                            }
                        }
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            .navigationTitle("VRMRealityKit")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.visible, for: .navigationBar)
            #endif
            .toolbar {
                #if os(iOS)
                let leadingPlacement: ToolbarItemPlacement = .topBarLeading
                let trailingPlacement: ToolbarItemPlacement = .topBarTrailing
                #else
                let leadingPlacement: ToolbarItemPlacement = .navigation
                let trailingPlacement: ToolbarItemPlacement = .primaryAction
                #endif
                ToolbarItem(placement: leadingPlacement) {
                    Menu {
                        Section("Bundled Samples") {
                            ForEach(BundledSample.allCases) { sample in
                                Button {
                                    Task { await viewModel.loadBundledSample(sample) }
                                } label: {
                                    Label(
                                        sample.displayName,
                                        systemImage: viewModel.selectedSample == sample ? "checkmark" : "person.crop.square"
                                    )
                                }
                            }
                        }
                        Divider()
                        Button {
                            showFileImporter = true
                        } label: {
                            Label("Import .vrm File…", systemImage: "folder")
                        }
                    } label: {
                        Label("Models", systemImage: "person.2.crop.square.stack")
                    }
                }
                ToolbarItemGroup(placement: trailingPlacement) {
                    Button {
                        showControls = true
                    } label: {
                        Label("Inspector", systemImage: "slider.horizontal.3")
                    }
                }
            }
            .sheet(isPresented: $showControls) {
                ControlsSheetView(viewModel: viewModel)
                    .presentationDetents([.fraction(0.45), .large])
                    .presentationDragIndicator(.visible)
                    .presentationBackgroundInteraction(.enabled(upThrough: .fraction(0.45)))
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
                    await viewModel.loadBundledSample(.seedSan)
                }
            }
            .task {
                let start = Date()
                while !Task.isCancelled {
                    let elapsed = Float(Date().timeIntervalSince(start))
                    viewModel.tickLiveDemos(elapsed: elapsed)
                    try? await Task.sleep(for: .milliseconds(16))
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
                viewModel.cameraDistance = min(max(start / scale, 0.45), 6.0)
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
                Section("Pose & View") {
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

                    Picker("FirstPerson View Mode", selection: $viewModel.viewMode) {
                        Text("Third Person").tag(VRMComponent.ViewMode.thirdPerson)
                        Text("First Person").tag(VRMComponent.ViewMode.firstPerson)
                    }
                    .pickerStyle(.segmented)
                }

                Section {
                    Toggle("Enable VRIK", isOn: $viewModel.isVRIKEnabled)
                    if viewModel.isVRIKEnabled {
                        Toggle("Auto Demo Motion", isOn: $viewModel.isVRIKAutoDemoEnabled)
                        Toggle("Procedural Locomotion", isOn: $viewModel.isVRIKLocomotionEnabled)
                        Toggle("Show Target Gizmos", isOn: $viewModel.showsVRIKTargetGizmos)

                        if !viewModel.isVRIKAutoDemoEnabled {
                            ikPositionSliders(
                                label: "Head (Green)",
                                vector: $viewModel.ikHeadPosition,
                                xRange: -0.5...0.5,
                                yRange: 0.8...1.8,
                                zRange: -0.4...0.4
                            )
                            ikPositionSliders(
                                label: "Left Hand (Blue)",
                                vector: $viewModel.ikLeftHandPosition,
                                xRange: -0.3...0.7,
                                yRange: 0.6...1.8,
                                zRange: -0.3...0.6
                            )
                            ikPositionSliders(
                                label: "Right Hand (Red)",
                                vector: $viewModel.ikRightHandPosition,
                                xRange: -0.7...0.3,
                                yRange: 0.6...1.8,
                                zRange: -0.3...0.6
                            )
                        }
                    }
                } header: {
                    HStack {
                        Text("VR Inverse Kinematics")
                        Spacer()
                        if viewModel.isVRIKEnabled {
                            Button("Reset") {
                                viewModel.resetVRIKTargets()
                            }
                            .font(.caption)
                        }
                    }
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

                Section("LookAt (\(viewModel.lookAtModeLabel))") {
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
                    Toggle("Auto Wind Gust", isOn: $viewModel.isWindGustEnabled)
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
                    Toggle("Show SpringBone Gizmos", isOn: $viewModel.showsSpringBoneGizmos)
                    Button("Reset SpringBones & Wind") {
                        viewModel.resetSpringBones()
                    }
                }

                Section {
                    Toggle("Auto Orbit Light", isOn: $viewModel.isAutoOrbitLightEnabled)
                    Toggle("Show Light Position", isOn: $viewModel.showsLightGizmo)
                    VStack(alignment: .leading) {
                        Text("Azimuth: \(Int(viewModel.lightAzimuth))°")
                            .font(.caption)
                        Slider(value: $viewModel.lightAzimuth, in: -180...180)
                    }
                    VStack(alignment: .leading) {
                        Text("Elevation: \(Int(viewModel.lightElevation))°")
                            .font(.caption)
                        Slider(value: $viewModel.lightElevation, in: -60...85)
                    }
                    VStack(alignment: .leading) {
                        Text("Key Light Intensity: \(Int(viewModel.lightIntensity))")
                            .font(.caption)
                        Slider(value: $viewModel.lightIntensity, in: 0...6000)
                    }
                    VStack(alignment: .leading) {
                        Text("Fill Light Intensity: \(Int(viewModel.fillLightIntensity))")
                            .font(.caption)
                        Slider(value: $viewModel.fillLightIntensity, in: 0...3000)
                    }
                    ColorPicker("Key Light Color", selection: $viewModel.lightColor, supportsOpacity: false)
                } header: {
                    HStack {
                        Text("Lighting")
                        Spacer()
                        Button("Reset") {
                            viewModel.resetLighting()
                        }
                        .font(.caption)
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
                        if let thumb = vrm.document.thumbnailImage() {
                            HStack(spacing: 12) {
                                thumb
                                    .resizable()
                                    .scaledToFill()
                                    .frame(width: 64, height: 64)
                                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(vrm.meta.name)
                                        .font(.headline)
                                    if let version = vrm.meta.version, !version.isEmpty {
                                        Text("Version \(version)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                    Text(viewModel.versionLabel)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 4)
                        }
                        LabeledContent("Name", value: vrm.meta.name)
                        LabeledContent("Format", value: viewModel.versionLabel)
                        LabeledContent("LookAt Type", value: viewModel.lookAtModeLabel)
                        LabeledContent("Humanoid Bones", value: "\(vrm.document.humanoid.humanBones.count)")
                        LabeledContent("Expressions", value: "\(vrm.document.expressions.count)")
                        LabeledContent("Spring Chains", value: "\(vrm.document.springBone.springs.count)")
                        LabeledContent("Constraints", value: "\(vrm.document.nodeConstraints.count)")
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

                    if let report = viewModel.validationReport {
                        Section("VRM 1.0 Validation") {
                            HStack {
                                Image(systemName: report.isValid ? "checkmark.seal.fill" : "exclamationmark.triangle.fill")
                                    .foregroundStyle(report.isValid ? .green : .orange)
                                Text(report.isValid ? "Valid" : "Validation Issues Found")
                                    .font(.subheadline.weight(.medium))
                                Spacer()
                                Text("\(report.errors.count)E / \(report.warnings.count)W")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            if !report.issues.isEmpty {
                                ForEach(Array(report.issues.enumerated()), id: \.offset) { _, issue in
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(issue.code)
                                            .font(.caption.monospaced().weight(.semibold))
                                            .foregroundStyle(issue.severity == .error ? .red : .orange)
                                        Text(issue.message)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("VRM Inspector")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                #if os(iOS)
                let donePlacement: ToolbarItemPlacement = .topBarTrailing
                #else
                let donePlacement: ToolbarItemPlacement = .confirmationAction
                #endif
                ToolbarItem(placement: donePlacement) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }

    @ViewBuilder
    private func ikPositionSliders(
        label: String,
        vector: Binding<SIMD3<Float>>,
        xRange: ClosedRange<Float>,
        yRange: ClosedRange<Float>,
        zRange: ClosedRange<Float>
    ) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label)
                .font(.caption.bold())
            HStack {
                Text("X \(vector.wrappedValue.x, specifier: "%.2f")")
                    .font(.caption2.monospacedDigit())
                    .frame(width: 48, alignment: .leading)
                Slider(
                    value: Binding(get: { vector.wrappedValue.x }, set: { vector.wrappedValue.x = $0 }),
                    in: xRange
                )
            }
            HStack {
                Text("Y \(vector.wrappedValue.y, specifier: "%.2f")")
                    .font(.caption2.monospacedDigit())
                    .frame(width: 48, alignment: .leading)
                Slider(
                    value: Binding(get: { vector.wrappedValue.y }, set: { vector.wrappedValue.y = $0 }),
                    in: yRange
                )
            }
            HStack {
                Text("Z \(vector.wrappedValue.z, specifier: "%.2f")")
                    .font(.caption2.monospacedDigit())
                    .frame(width: 48, alignment: .leading)
                Slider(
                    value: Binding(get: { vector.wrappedValue.z }, set: { vector.wrappedValue.z = $0 }),
                    in: zRange
                )
            }
        }
    }
}
