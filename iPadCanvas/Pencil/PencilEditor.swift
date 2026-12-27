import PencilKit
import SwiftUI
import UIKit

/// Present in a fullScreenCover. Reopen with the original background and the
/// returned PKDrawing data. The flattened image is for previews and sharing.
struct PencilEditor: View {
    let background: UIImage?
    let drawingData: Data?
    let onSave: (UIImage, Data) -> Void
    @Environment(\.dismiss) private var dismiss

    init(background: UIImage?, drawingData: Data?, onSave: @escaping (UIImage, Data) -> Void) {
        self.background = background
        self.drawingData = drawingData
        self.onSave = onSave
    }

    var body: some View {
        EditorHost(background: background, drawingData: drawingData, save: onSave) {
            dismiss()
        }
        .ignoresSafeArea()
        .interactiveDismissDisabled()
    }
}

private struct EditorHost: UIViewControllerRepresentable {
    let background: UIImage?
    let drawingData: Data?
    let save: (UIImage, Data) -> Void
    let close: () -> Void

    func makeUIViewController(context: Context) -> UINavigationController {
        let editor = PencilPageController(background: background, drawingData: drawingData,
                                          save: save, close: close)
        return UINavigationController(rootViewController: editor)
    }

    func updateUIViewController(_ controller: UINavigationController, context: Context) {
        // Never reassign the drawing as the underlying chat streams or updates.
        guard let page = controller.viewControllers.first as? PencilPageController else { return }
        page.save = save
        page.close = close
    }
}

private final class PencilPageController: UIViewController, PKCanvasViewDelegate, PKToolPickerObserver {
    var save: (UIImage, Data) -> Void
    var close: () -> Void

    private let canvas = PKCanvasView()
    private let picker = PKToolPicker()
    private let paper = UIImageView()
    private let viewport = UIView()
    private let pageClip = UIView()
    private let pageSize: CGSize
    private let originalDrawing: PKDrawing?
    private var fitScale: CGFloat = 0
    private var updatingLayout = false
    private var usingTool = false
    private var saving = false
    private var finishStroke: Task<Void, Never>?
    private lazy var feedback = UICanvasFeedbackGenerator(view: canvas)

    private lazy var undoButton = button("arrow.uturn.backward", "撤销", #selector(undoStroke))
    private lazy var redoButton = button("arrow.uturn.forward", "重做", #selector(redoStroke))
    private lazy var cancelButton = button("xmark", "取消", #selector(cancel))
    private lazy var saveButton = button("checkmark", "保存批注", #selector(commit))
    private lazy var options = UIBarButtonItem(image: UIImage(systemName: "ellipsis"), menu: UIMenu())

    init(background: UIImage?, drawingData: Data?, save: @escaping (UIImage, Data) -> Void,
         close: @escaping () -> Void) {
        self.save = save
        self.close = close
        self.pageSize = PencilPage.pageSize(for: background?.size)
        if let drawingData {
            self.originalDrawing = try? PKDrawing(data: drawingData)
        } else {
            self.originalDrawing = PKDrawing()
        }
        super.init(nibName: nil, bundle: nil)
        paper.image = background
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    private func button(_ symbol: String, _ label: String, _ action: Selector) -> UIBarButtonItem {
        let item = UIBarButtonItem(image: UIImage(systemName: symbol), style: .plain,
                                   target: self, action: action)
        item.accessibilityLabel = label
        return item
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = paper.image == nil ? "手写" : "图片批注"
        view.backgroundColor = .systemGroupedBackground
        saveButton.style = .prominent
        options.accessibilityLabel = "绘图设置"
        navigationItem.leftBarButtonItems = [cancelButton, undoButton, redoButton]
        navigationItem.rightBarButtonItems = [saveButton, options]

        view.addSubview(viewport)
        viewport.addSubview(pageClip)
        pageClip.clipsToBounds = true
        pageClip.addSubview(paper)
        pageClip.addSubview(canvas)
        paper.backgroundColor = .white
        paper.contentMode = .scaleToFill
        canvas.accessibilityLabel = "手写批注画布"
        canvas.accessibilityHint = "用双指移动或缩放，在绘图设置中选择是否可用手指绘制。"
        canvas.backgroundColor = .clear
        canvas.isOpaque = false
        canvas.overrideUserInterfaceStyle = .light
        canvas.contentInsetAdjustmentBehavior = .never
        canvas.showsHorizontalScrollIndicator = false
        canvas.showsVerticalScrollIndicator = false
        canvas.bouncesZoom = false
        canvas.drawingPolicy = .default
        if let originalDrawing { canvas.drawing = originalDrawing }
        canvas.contentSize = pageSize
        canvas.delegate = self

        // Let PencilKit own Pencil tap, squeeze, roll and hover, including the
        // system gesture preferences. A second UIPencilInteraction could intercept them.
        picker.colorUserInterfaceStyle = .light
        picker.stateAutosaveName = "PencilEditor.tools"
        picker.addObserver(canvas)
        picker.addObserver(self)
        canvas.pencilKitResponderState.activeToolPicker = picker
        canvas.pencilKitResponderState.toolPickerVisibility = .visible
        updateOptions()
        refreshControls()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        guard originalDrawing != nil else {
            let alert = UIAlertController(title: "无法读取原笔迹",
                message: "请检查批注文件或系统版本。现有批注会保留。", preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "返回", style: .default) { [weak self] _ in self?.close() })
            present(alert, animated: true)
            return
        }
        canvas.becomeFirstResponder()
        view.setNeedsLayout()
        refreshControls()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        canvas.resignFirstResponder()
    }

    private func updateOptions() {
        let fit = UIAction(title: "适合窗口", image: UIImage(systemName: "arrow.up.left.and.arrow.down.right")) {
            [weak self] _ in self?.fitToWindow()
        }
        let choices: [(String, PKCanvasViewDrawingPolicy)] = [
            ("遵循系统设置", .default), ("仅 Apple Pencil", .pencilOnly), ("也可用手指绘制", .anyInput)
        ]
        let input = choices.map { label, policy in
            UIAction(title: label, state: canvas.drawingPolicy == policy ? .on : .off) { [weak self] _ in
                guard let self else { return }
                canvas.drawingPolicy = policy
                picker.showsDrawingPolicyControls = policy == .default
                updateOptions()
                canvas.becomeFirstResponder()
            }
        }
        let showTools = UIAction(title: "显示工具盘", image: UIImage(systemName: "pencil.tip.crop.circle")) {
            [weak self] _ in
            self?.canvas.pencilKitResponderState.toolPickerVisibility = .visible
            self?.canvas.becomeFirstResponder()
        }
        options.menu = UIMenu(children: [fit, showTools, UIMenu(title: "绘图方式", options: .displayInline, children: input)])
    }

    // MARK: - Keep drawing units independent of viewport, backing image scale and rotation

    func toolPickerFramesObscuredDidChange(_ toolPicker: PKToolPicker) {
        view.setNeedsLayout()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        var frame = view.safeAreaLayoutGuide.layoutFrame
        if picker.isVisible {
            let covered = picker.frameObscured(in: view)
            if !covered.isNull, covered.maxY >= frame.maxY, covered.minY > frame.minY {
                frame.size.height = min(frame.height, covered.minY - frame.minY)
            }
        }
        guard frame.width > 32, frame.height > 32 else { return }
        let previous = viewport.bounds.size
        viewport.frame = frame.insetBy(dx: 12, dy: 12)
        let size = viewport.bounds.size
        guard size != previous || fitScale == 0 else { return }

        let oldZoom = canvas.zoomScale
        let relative = fitScale > 0 ? max(1, oldZoom / fitScale) : 1
        let focus = CGPoint(x: canvas.bounds.midX / oldZoom, y: canvas.bounds.midY / oldZoom)
        updatingLayout = true
        canvas.frame = viewport.bounds
        fitScale = min(size.width / pageSize.width, size.height / pageSize.height)
        canvas.minimumZoomScale = min(fitScale, canvas.minimumZoomScale)
        canvas.maximumZoomScale = max(fitScale * 8, 1)
        canvas.minimumZoomScale = fitScale
        canvas.zoomScale = fitScale * relative
        updatingLayout = false
        recenterPaper()
        let zoom = canvas.zoomScale
        let inset = canvas.contentInset
        canvas.contentOffset = CGPoint(
            x: max(-inset.left, min(pageSize.width * zoom - size.width + inset.right,
                                    focus.x * zoom - size.width / 2)),
            y: max(-inset.top, min(pageSize.height * zoom - size.height + inset.bottom,
                                   focus.y * zoom - size.height / 2))
        )
        positionPaper()
    }

    private var scaledSize: CGSize {
        CGSize(width: pageSize.width * canvas.zoomScale, height: pageSize.height * canvas.zoomScale)
    }

    private func recenterPaper() {
        let size = scaledSize
        let dx = max(0, (canvas.bounds.width - size.width) / 2)
        let dy = max(0, (canvas.bounds.height - size.height) / 2)
        let inset = UIEdgeInsets(top: dy, left: dx, bottom: dy, right: dx)
        if inset != canvas.contentInset { canvas.contentInset = inset }
    }

    private func positionPaper() {
        guard !updatingLayout, fitScale > 0 else { return }
        let origin = CGPoint(x: -canvas.contentOffset.x, y: -canvas.contentOffset.y)
        let rect = CGRect(origin: origin, size: scaledSize)
        // Clip the parent, not PencilKit's internal tile views. Matching the
        // frame and bounds leaves both children in viewport coordinates.
        let visible = viewport.bounds.intersection(rect)
        guard !visible.isNull else { return }
        pageClip.frame = visible
        pageClip.bounds = visible
        paper.frame = rect
    }

    func scrollViewDidScroll(_ scrollView: UIScrollView) { positionPaper() }

    func scrollViewDidZoom(_ scrollView: UIScrollView) {
        guard !updatingLayout else { return }
        recenterPaper()
        positionPaper()
    }

    func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
        guard !updatingLayout, fitScale > 0, scale > fitScale, scale / fitScale < 1.025 else { return }
        fitToWindow()
        guard UserDefaults.standard.object(forKey: "feedback") as? Bool != false else { return }
        feedback.alignmentOccurred(at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
    }

    private func fitToWindow() {
        guard fitScale > 0 else { return }
        canvas.zoomScale = fitScale
        recenterPaper()
        canvas.contentOffset = CGPoint(x: -canvas.contentInset.left, y: -canvas.contentInset.top)
        positionPaper()
    }

    // MARK: - Editing and export

    func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
        finishStroke?.cancel()
        usingTool = true
        refreshControls()
    }

    func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
        // PencilKit may still be waiting for final pressure samples after pen-up.
        finishStroke = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(160))
            guard !Task.isCancelled, let self else { return }
            usingTool = false
            refreshControls()
        }
    }

    func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
        refreshControls()
    }

    private func refreshControls() {
        let ready = !usingTool && !saving && originalDrawing != nil
        undoButton.isEnabled = ready && canvas.undoManager?.canUndo == true
        redoButton.isEnabled = ready && canvas.undoManager?.canRedo == true
        saveButton.isEnabled = ready
        cancelButton.isEnabled = !usingTool && !saving
        options.isEnabled = ready
    }

    @objc private func undoStroke() {
        canvas.undoManager?.undo()
        refreshControls()
    }

    @objc private func redoStroke() {
        canvas.undoManager?.redo()
        refreshControls()
    }

    @objc private func cancel() {
        guard let originalDrawing, canvas.drawing != originalDrawing else { close(); return }
        let alert = UIAlertController(title: "放弃本次批注？", message: "未保存的修改将丢失。", preferredStyle: .alert)
        alert.addAction(UIAlertAction(title: "继续编辑", style: .cancel))
        alert.addAction(UIAlertAction(title: "放弃修改", style: .destructive) { [weak self] _ in self?.close() })
        present(alert, animated: true)
    }

    @objc private func commit() {
        guard !saving, !usingTool, originalDrawing != nil else { return }
        saving = true
        refreshControls()
        canvas.isUserInteractionEnabled = false
        canvas.resignFirstResponder()
        title = "正在合成…"
        let page = PencilPage(size: pageSize, background: paper.image, drawing: canvas.drawing)
        Task { [weak self] in
            let (image, data) = await Task.detached(priority: .userInitiated) {
                page.export()
            }.value
            guard let self else { return }
            save(image, data)
            close()
        }
    }
}

/// The image and the drawing share a stable page coordinate system, regardless
/// of the window size, image orientation or UIImage scale when reopening.
private struct PencilPage: Sendable {
    let size: CGSize
    let background: UIImage?
    let drawing: PKDrawing

    static func pageSize(for image: CGSize?) -> CGSize {
        guard let image, image.width > 0, image.height > 0 else { return CGSize(width: 1200, height: 900) }
        let factor = 1200 / max(image.width, image.height)
        return CGSize(width: image.width * factor, height: image.height * factor)
    }

    nonisolated func export() -> (UIImage, Data) {
        let bounds = CGRect(origin: .zero, size: size)
        let edge = background.map { max($0.size.width, $0.size.height) * $0.scale } ?? 2400
        // Keep a 4K screenshot sharp without allocating a full-size camera frame for each layer.
        let scale = min(max(1200, edge), 4096) / max(size.width, size.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        format.preferredRange = .standard
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
                UIColor.white.setFill()
                context.fill(bounds)
                background?.draw(in: bounds)
                drawing.image(from: bounds, scale: scale).draw(in: bounds)
            }
        }
        return (image, drawing.dataRepresentation())
    }
}
