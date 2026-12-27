// Copyright Ayers Electronics Inc. All rights reserved.
import UIKit
import UniformTypeIdentifiers

/// The system's own folder picker. Howland can open only what is chosen in it.
final class FolderPicker: NSObject, UIDocumentPickerDelegate {
    private var done: ((URL?) -> Void)?

    init(done: @escaping (URL?) -> Void) { self.done = done }

    func show(from controller: UIViewController) {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        picker.delegate = self
        controller.present(picker, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { finish(urls.first) }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { finish(nil) }

    private func finish(_ folder: URL?) {
        done?(folder)
        done = nil
    }
}
