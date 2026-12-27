// Copyright Ayers Electronics Inc. All rights reserved.
import AVFoundation
import UIKit

/// Shows the camera until it reads a Howland setup code. No picture is kept.
final class CodeScanner: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "repair.ayers.howland.camera")
    private let note = UILabel()
    private var preview: AVCaptureVideoPreviewLayer?
    private var done: ((String?) -> Void)?

    init(done: @escaping (String?) -> Void) {
        self.done = done
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { nil }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        note.text = "Point the camera at the code on the main computer."
        note.textColor = .white
        note.font = .preferredFont(forTextStyle: .body)
        note.adjustsFontForContentSizeCategory = true
        note.numberOfLines = 0
        note.textAlignment = .center
        let close = UIButton(type: .system, primaryAction: UIAction(title: "Cancel") { [weak self] _ in self?.finish(nil) })
        close.tintColor = .white
        close.titleLabel?.font = .preferredFont(forTextStyle: .headline)
        for item in [note, close] {
            item.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(item)
        }
        let safe = view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            note.topAnchor.constraint(equalTo: safe.topAnchor, constant: 20),
            note.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 24),
            note.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -24),
            close.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -20),
            close.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            close.heightAnchor.constraint(greaterThanOrEqualToConstant: 44)
        ])
        AVCaptureDevice.requestAccess(for: .video) { [weak self] allowed in
            DispatchQueue.main.async { allowed ? self?.begin() : self?.unavailable() }
        }
    }

    private func begin() {
        let output = AVCaptureMetadataOutput()
        guard let camera = AVCaptureDevice.default(for: .video), let input = try? AVCaptureDeviceInput(device: camera),
              session.canAddInput(input), session.canAddOutput(output) else { return unavailable() }
        session.addInput(input)
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: .main)
        output.metadataObjectTypes = [.qr]
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.insertSublayer(layer, at: 0)
        preview = layer
        queue.async { [session] in session.startRunning() }
    }

    private func unavailable() {
        note.text = "Howland cannot use the camera. Allow it in Settings, or cancel and type the code."
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        preview?.frame = view.bounds
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject], from connection: AVCaptureConnection) {
        for case let code as AVMetadataMachineReadableCodeObject in objects {
            guard let text = code.stringValue else { continue }
            do {
                _ = try PairingLink.parse(text, scheme: "howland")
                return finish(text)
            } catch PairingLink.Refusal.version {
                note.text = LinkError.version.errorDescription
            } catch {
                note.text = "That is not a Howland code. Show one in Howland's settings on the main computer."
            }
        }
    }

    private func finish(_ link: String?) {
        guard let done else { return }
        self.done = nil
        queue.async { [session] in session.stopRunning() }
        dismiss(animated: true) { done(link) }
    }
}
