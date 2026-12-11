import AVFoundation
import PhotosUI
import SwiftUI
import UIKit

@MainActor
struct LookView: View {
    @Environment(AppModel.self) private var model
    @State private var libraryItem: PhotosPickerItem?
    @State private var showStillCamera = false
    @State private var draftImage: UIImage?
    @State private var draftName = ""
    @State private var draftTargetID: UUID?
    @State private var markRect: CGRect?
    @State private var sampleScan: SampleScan?
    @State private var selectedInstances: Set<Int> = []
    @State private var findingObjects = false
    @State private var drawManually = false
    @State private var scanToken = UUID()
    @State private var renameTarget: VisualTarget?

    var body: some View {
        let vision = model.vision
        ZStack {
            NeonBackground()
            VStack(alignment: .leading, spacing: 12) {
                Text("LOOK")
                    .font(SGTheme.title)
                    .foregroundStyle(SGTheme.cyan)
                    .padding(.top, 12)
                Text("Photograph a scene, then tap the outlined items. A match alarms and circles it.")
                    .font(SGTheme.micro)
                    .foregroundStyle(SGTheme.dim)

                preview
                    .frame(maxWidth: .infinity)
                    .frame(height: 340)

                Text(statusLine)
                    .font(SGTheme.micro)
                    .foregroundStyle(SGTheme.cyan)
                    .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 10) {
                    NeonButton(title: "TAKE PHOTO", color: SGTheme.cyan) {
                        draftTargetID = nil
                        vision.pauseForStillCapture {
                            showStillCamera = true
                        }
                    }
                    PhotosPicker(selection: $libraryItem, matching: .images) {
                        Text("LIBRARY")
                            .font(.system(size: 14, weight: .bold, design: .monospaced))
                            .tracking(2)
                            .foregroundStyle(SGTheme.magenta)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 14)
                            .background(SGTheme.magenta.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(SGTheme.magenta, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                if vision.targets.isEmpty {
                    Text("NO OBJECT MARKED")
                        .font(.system(size: 14, weight: .bold, design: .monospaced))
                        .foregroundStyle(SGTheme.dim)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 18)
                        .neonPanel(SGTheme.blue)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(vision.targets) { target in
                                targetCard(target)
                            }
                        }
                    }
                    .frame(height: 132)
                }

                labeledThreshold
                armButton
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .onChange(of: libraryItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self),
                   let image = UIImage(data: data) {
                    openDraft(image, targetID: nil)
                }
                libraryItem = nil
            }
        }
        .sheet(isPresented: $showStillCamera, onDismiss: resumeWatch) {
            StillCameraPicker(
                onImage: { image in
                    showStillCamera = false
                    openDraft(image, targetID: draftTargetID)
                },
                onCancel: { showStillCamera = false }
            )
            .ignoresSafeArea()
        }
        .sheet(isPresented: draftPresented) {
            nameSheet
                .interactiveDismissDisabled(true)
        }
        .sheet(item: $renameTarget) { target in
            RenameObjectSheet(name: target.name) { name in
                model.vision.rename(id: target.id, to: name)
                renameTarget = nil
            } onCancel: {
                renameTarget = nil
            }
        }
    }

    private var preview: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color.black)
            if model.vision.running {
                CameraPreview(session: model.vision.camera)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                BoxOverlay(boxes: model.vision.boxes, videoSize: model.vision.videoSize)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            } else {
                VStack(spacing: 8) {
                    Image(systemName: "viewfinder")
                        .font(.system(size: 36, weight: .light))
                        .foregroundStyle(SGTheme.cyan)
                    Text("CAMERA IS OFF")
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.dim)
                }
            }
        }
        .neonPanel(SGTheme.cyan)
    }

    private var statusLine: String {
        if let best = model.vision.boxes.first {
            return "LOCK  \(best.name.uppercased())  \(Int((best.similarity * 100).rounded()))%"
        }
        if model.vision.running {
            return "SCANNING  ·  \(model.vision.targets.filter(\.armed).count) OBJECTS ARMED"
        }
        return "FOREGROUND ONLY  ·  SEVERAL OBJECTS CAN BE ARMED"
    }

    private var labeledThreshold: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("MATCH  \(Int((model.settings.visualSimilarityThreshold * 100).rounded()))%")
                .font(SGTheme.micro)
                .foregroundStyle(SGTheme.dim)
            Slider(
                value: Bindable(model.settings).visualSimilarityThreshold,
                in: 0.50...0.90,
                step: 0.01
            )
            .tint(SGTheme.cyan)
            .onChange(of: model.settings.visualSimilarityThreshold) { _, value in
                model.vision.matchThreshold = Float(value)
            }
        }
    }

    private var armButton: some View {
        Group {
            if model.vision.wantsRun {
                NeonButton(title: "DISARM CAMERA", color: SGTheme.magenta) {
                    model.vision.disarm()
                }
            } else {
                NeonButton(title: "ARM CAMERA", color: SGTheme.cyan) {
                    model.vision.arm()
                }
            }
        }
    }

    private func targetCard(_ target: VisualTarget) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            thumbnail(target)
                .frame(width: 96, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            Text(target.name.uppercased())
                .font(.system(size: 11, weight: .bold, design: .monospaced))
                .foregroundStyle(SGTheme.text)
                .lineLimit(1)
            HStack(spacing: 6) {
                Button {
                    model.vision.setArmed(id: target.id, armed: !target.armed)
                } label: {
                    Image(systemName: target.armed ? "scope" : "scope")
                        .foregroundStyle(target.armed ? SGTheme.bg : SGTheme.cyan)
                        .frame(width: 28, height: 28)
                        .background(target.armed ? SGTheme.cyan : SGTheme.cyan.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(target.armed ? "Disarm \(target.name)" : "Arm \(target.name)")
                Button {
                    renameTarget = target
                } label: {
                    Image(systemName: "pencil")
                        .foregroundStyle(SGTheme.cyan)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Rename \(target.name)")
                Button {
                    draftTargetID = target.id
                    model.vision.pauseForStillCapture {
                        showStillCamera = true
                    }
                } label: {
                    Image(systemName: "plus.viewfinder")
                        .foregroundStyle(SGTheme.magenta)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add an angle of \(target.name)")
                Button {
                    model.vision.delete(id: target.id)
                } label: {
                    Image(systemName: "trash")
                        .foregroundStyle(SGTheme.red)
                        .frame(width: 28, height: 28)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Delete \(target.name)")
            }
        }
        .padding(8)
        .background(SGTheme.panel, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(target.armed ? SGTheme.cyan : SGTheme.blue, lineWidth: 1)
        )
    }

    @ViewBuilder
    private func thumbnail(_ target: VisualTarget) -> some View {
        if let image = model.vision.thumbnail(for: target) {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else {
            Rectangle().fill(SGTheme.panel)
        }
    }

    private var draftPresented: Binding<Bool> {
        Binding(
            get: { draftImage != nil },
            set: { open in
                if !open { clearDraft() }
            }
        )
    }

    private var pickStatus: String {
        if drawManually {
            return markRect == nil
                ? "Drag a circle around the item. The match uses the inside of that circle."
                : "Drag again to redraw. Save uses only the circled area."
        }
        if findingObjects { return "FINDING OBJECTS" }
        let count = sampleScan?.objects.count ?? 0
        if count == 0 { return "NO SEPARATE ITEM FOUND. DRAW A CIRCLE, OR SAVE THE FULL FRAME." }
        if draftTargetID != nil { return "Tap the outline of the item to add as another angle." }
        return "\(count) ITEMS OUTLINED  ·  \(selectedInstances.count) CHECKED. TAP EACH ONE YOU WANT."
    }

    private var saveTitle: String {
        if drawManually { return "SAVE CIRCLE" }
        if draftTargetID != nil { return "SAVE ANGLE" }
        if selectedInstances.count > 1 { return "SAVE \(selectedInstances.count) OBJECTS" }
        return "SAVE OBJECT"
    }

    private var saveEnabled: Bool {
        if drawManually { return markRect != nil }
        if draftTargetID != nil { return selectedInstances.count == 1 }
        return !selectedInstances.isEmpty
    }

    private var nameSheet: some View {
        ZStack {
            NeonBackground()
            VStack(alignment: .leading, spacing: 12) {
                Text(sheetTitle)
                    .font(.system(size: 20, weight: .heavy, design: .monospaced))
                    .foregroundStyle(SGTheme.cyan)
                Text(pickStatus)
                    .font(SGTheme.micro)
                    .foregroundStyle(SGTheme.dim)
                if let image = draftImage {
                    markCanvas(image)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .neonPanel(SGTheme.cyan)
                }
                if showsNameField {
                    TextField("OBJECT NAME", text: $draftName)
                        .textInputAutocapitalization(.characters)
                        .font(SGTheme.mono)
                        .padding(12)
                        .neonPanel(SGTheme.blue)
                } else if draftTargetID != nil {
                    Text("This angle is saved on the same object. Up to \(VisualTarget.maxAngles) angles.")
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.dim)
                } else if selectedInstances.count > 1 {
                    Text("Each checked item is saved on its own. Rename them from the list.")
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.dim)
                }
                NeonButton(title: saveTitle, color: SGTheme.cyan) {
                    if drawManually {
                        commitDraft(fullFrame: false)
                    } else {
                        commitSelection()
                    }
                }
                .opacity(saveEnabled ? 1 : 0.35)
                .allowsHitTesting(saveEnabled)
                if drawManually {
                    if !(sampleScan?.objects.isEmpty ?? true) {
                        NeonButton(title: "USE OUTLINES", color: SGTheme.blue, filled: false) {
                            drawManually = false
                        }
                    }
                } else {
                    NeonButton(title: "DRAW INSTEAD", color: SGTheme.blue, filled: false) {
                        drawManually = true
                    }
                }
                NeonButton(title: "USE FULL FRAME", color: SGTheme.blue, filled: false) {
                    commitDraft(fullFrame: true)
                }
                NeonButton(title: "CANCEL", color: SGTheme.magenta, filled: false) {
                    clearDraft()
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    private var sheetTitle: String {
        if drawManually { return draftTargetID == nil ? "CIRCLE THE OBJECT" : "CIRCLE THIS ANGLE" }
        return draftTargetID == nil ? "TAP OBJECTS" : "TAP THIS ANGLE"
    }

    private var showsNameField: Bool {
        guard draftTargetID == nil else { return false }
        if drawManually { return true }
        return selectedInstances.count <= 1
    }

    @ViewBuilder
    private func markCanvas(_ image: UIImage) -> some View {
        if drawManually {
            ObjectMarkCanvas(image: image, mark: markRect) { rect in
                markRect = rect
            }
        } else if let sampleScan, !findingObjects {
            SamplePickCanvas(image: image, scan: sampleScan, selected: selectedInstances) { instance in
                toggleInstance(instance)
            }
        } else {
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                ProgressView()
                    .tint(SGTheme.cyan)
            }
        }
    }

    private func toggleInstance(_ instance: Int) {
        if draftTargetID != nil {
            selectedInstances = [instance]
            return
        }
        if selectedInstances.contains(instance) {
            selectedInstances.remove(instance)
        } else {
            selectedInstances.insert(instance)
        }
    }

    private func openDraft(_ image: UIImage, targetID: UUID?) {
        let token = UUID()
        draftImage = image
        draftTargetID = targetID
        markRect = nil
        sampleScan = nil
        selectedInstances = []
        drawManually = false
        findingObjects = true
        scanToken = token
        if targetID == nil {
            draftName = "OBJECT \(model.vision.targets.count + 1)"
        }
        let prepared = ImagePrep.fit(image)
        guard let cgImage = prepared.cgImage else {
            findingObjects = false
            return
        }
        Task {
            let scan = await Task.detached(priority: .userInitiated) {
                SampleSegmenter.scan(cgImage: cgImage)
            }.value
            guard scanToken == token else { return }
            sampleScan = scan
            findingObjects = false
        }
    }

    private func commitSelection() {
        guard let source = draftImage, let scan = sampleScan else { return }
        let chosen = scan.objects.filter { selectedInstances.contains($0.instance) }
        guard !chosen.isEmpty else { return }
        if let id = draftTargetID, let object = chosen.first {
            model.vision.addAngle(image: crop(source, to: object), to: id)
        } else if chosen.count == 1, let object = chosen.first {
            model.vision.add(image: crop(source, to: object), name: draftName)
        } else {
            let start = model.vision.targets.count
            let named = chosen.enumerated().map { offset, object in
                (name: "OBJECT \(start + offset + 1)", object: object)
            }
            for item in named.reversed() {
                model.vision.add(image: crop(source, to: item.object), name: item.name)
            }
        }
        clearDraft()
    }

    private func crop(_ image: UIImage, to object: SampleObject) -> UIImage {
        ImagePrep.crop(image, normalizedTopLeft: ImageCrop.padded(object.bounds))
    }

    private func commitDraft(fullFrame: Bool) {
        guard let source = draftImage else { return }
        let image: UIImage
        if fullFrame {
            image = source
        } else if let markRect {
            image = ImagePrep.crop(source, normalizedTopLeft: markRect)
        } else {
            return
        }
        if let id = draftTargetID {
            model.vision.addAngle(image: image, to: id)
        } else {
            model.vision.add(image: image, name: draftName)
        }
        clearDraft()
    }

    private func clearDraft() {
        draftImage = nil
        draftTargetID = nil
        markRect = nil
        sampleScan = nil
        selectedInstances = []
        findingObjects = false
        drawManually = false
        scanToken = UUID()
    }

    private func resumeWatch() {
        model.vision.follow(phase: model.coordinator.phase, active: true)
    }
}

private struct SamplePickCanvas: View {
    var image: UIImage
    var scan: SampleScan
    var selected: Set<Int>
    var onToggle: (Int) -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: geo.size.width, height: geo.size.height)
                ForEach(scan.objects) { object in
                    let chosen = selected.contains(object.instance)
                    let color = outlineColor(object.instance)
                    let path = contour(object, in: geo.size)
                    path
                        .fill(color.opacity(chosen ? 0.28 : 0.08))
                        .allowsHitTesting(false)
                    path
                        .stroke(color, style: StrokeStyle(lineWidth: chosen ? 3 : 1.5, lineJoin: .round))
                        .shadow(color: color.opacity(0.85), radius: chosen ? 6 : 2)
                        .allowsHitTesting(false)
                    Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(chosen ? SGTheme.bg : color)
                        .background(Circle().fill(chosen ? color : SGTheme.bg.opacity(0.72)))
                        .position(FrameMap.viewPoint(object.anchor, view: geo.size, image: image.size))
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                SpatialTapGesture()
                    .onEnded { value in
                        guard let point = FrameMap.normalizedPoint(
                            viewPoint: value.location,
                            view: geo.size,
                            image: image.size
                        ), let instance = scan.instance(at: point) else { return }
                        onToggle(instance)
                    }
            )
            .accessibilityLabel("Outlined objects. Tap one to check it.")
        }
    }

    private func contour(_ object: SampleObject, in view: CGSize) -> Path {
        let points = object.contour.map { FrameMap.viewPoint($0, view: view, image: image.size) }
        var path = Path()
        guard let first = points.first else { return path }
        path.move(to: first)
        for point in points.dropFirst() {
            path.addLine(to: point)
        }
        path.closeSubpath()
        return path
    }

    private func outlineColor(_ instance: Int) -> Color {
        let index = scan.objects.firstIndex { $0.instance == instance } ?? 0
        return [SGTheme.cyan, SGTheme.magenta, SGTheme.blue, SGTheme.red][index % 4]
    }
}

private struct ObjectMarkCanvas: View {
    var image: UIImage
    var mark: CGRect?
    var onMark: (CGRect) -> Void

    var body: some View {
        GeometryReader { geo in
            let box = mark.map { FrameMap.viewRect(normalized: $0, view: geo.size, image: image.size) }
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                if let box {
                    Path { path in
                        path.addRect(CGRect(origin: .zero, size: geo.size))
                        path.addEllipse(in: box)
                    }
                    .fill(Color.black.opacity(0.55), style: FillStyle(eoFill: true))
                    .allowsHitTesting(false)
                    Ellipse()
                        .stroke(SGTheme.cyan, lineWidth: 2)
                        .shadow(color: SGTheme.cyan.opacity(0.8), radius: 6)
                        .frame(width: max(8, box.width), height: max(8, box.height))
                        .position(x: box.midX, y: box.midY)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 8)
                    .onChanged { value in
                        guard let rect = FrameMap.markRect(
                            dragStart: value.startLocation,
                            dragEnd: value.location,
                            view: geo.size,
                            image: image.size
                        ) else { return }
                        onMark(rect)
                    }
            )
            .accessibilityLabel("Circle the object")
        }
    }
}

private struct BoxOverlay: View {
    var boxes: [VisualBox]
    var videoSize: CGSize

    var body: some View {
        GeometryReader { geo in
            let colors = [SGTheme.cyan, SGTheme.magenta, SGTheme.blue, SGTheme.red]
            ForEach(Array(boxes.enumerated()), id: \.element.id) { index, box in
                let rect = FrameMap.aspectFill(normalized: box.rect, view: geo.size, video: videoSize)
                let color = colors[index % colors.count]
                ZStack(alignment: .top) {
                    if box.contour.count >= 4 {
                        Path { path in
                            let points = box.contour.map {
                                FrameMap.aspectFillPoint($0, view: geo.size, video: videoSize)
                            }
                            path.move(to: points[0])
                            for point in points.dropFirst() {
                                path.addLine(to: point)
                            }
                            path.closeSubpath()
                        }
                        .stroke(color, style: StrokeStyle(lineWidth: 2, lineJoin: .round))
                        .shadow(color: color.opacity(0.8), radius: 6)
                    } else {
                        Ellipse()
                            .stroke(color, lineWidth: 2)
                            .shadow(color: color.opacity(0.8), radius: 6)
                    }
                    Text("\(box.name.uppercased())  \(Int((box.similarity * 100).rounded()))%")
                        .font(SGTheme.micro)
                        .foregroundStyle(SGTheme.text)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 3)
                        .background(SGTheme.bg.opacity(0.82), in: RoundedRectangle(cornerRadius: 4))
                        .offset(y: -22)
                }
                .frame(width: max(24, rect.width), height: max(24, rect.height))
                .position(x: rect.midX, y: rect.midY)
            }
        }
        .allowsHitTesting(false)
    }
}

private struct CameraPreview: UIViewRepresentable {
    var session: CameraSession

    func makeUIView(context: Context) -> PreviewHost {
        let view = PreviewHost()
        session.bind(preview: view.previewLayer)
        return view
    }

    func updateUIView(_ uiView: PreviewHost, context: Context) {
        if uiView.previewLayer.session !== session.session {
            session.bind(preview: uiView.previewLayer)
        }
    }
}

private final class PreviewHost: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
}

private struct StillCameraPicker: UIViewControllerRepresentable {
    var onImage: (UIImage) -> Void
    var onCancel: () -> Void

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator {
        Coordinator(onImage: onImage, onCancel: onCancel)
    }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let onImage: (UIImage) -> Void
        let onCancel: () -> Void

        init(onImage: @escaping (UIImage) -> Void, onCancel: @escaping () -> Void) {
            self.onImage = onImage
            self.onCancel = onCancel
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            let image = (info[.originalImage] as? UIImage)
            if let image {
                onImage(image)
            } else {
                onCancel()
            }
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            onCancel()
        }
    }
}

private struct RenameObjectSheet: View {
    @State var name: String
    var onSave: (String) -> Void
    var onCancel: () -> Void

    var body: some View {
        ZStack {
            NeonBackground()
            VStack(alignment: .leading, spacing: 16) {
                Text("RENAME OBJECT")
                    .font(.system(size: 20, weight: .heavy, design: .monospaced))
                    .foregroundStyle(SGTheme.cyan)
                TextField("NAME", text: $name)
                    .font(SGTheme.mono)
                    .padding(12)
                    .neonPanel(SGTheme.blue)
                NeonButton(title: "SAVE", color: SGTheme.cyan) { onSave(name) }
                NeonButton(title: "CANCEL", color: SGTheme.magenta, filled: false, action: onCancel)
                Spacer()
            }
            .padding(20)
        }
    }
}
