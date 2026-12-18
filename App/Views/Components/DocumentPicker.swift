import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// 原生 UIDocumentPickerViewController 封装：
/// 使用 `asCopy: true` 自动拷贝文件到可读临时目录，彻底避免 SwiftUI `.fileImporter` 选文件无响应或权限被拒问题。
struct DocumentPicker: UIViewControllerRepresentable {
    let onPick: (URL) -> Void

    static var allowedTypes: [UTType] {
        var types: [UTType] = [.commaSeparatedText, .spreadsheet, .data]
        if let xlsx = UTType("org.openxmlformats.spreadsheetml.sheet") {
            types.insert(xlsx, at: 0)
        }
        return types
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onPick: onPick)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: Self.allowedTypes,
            asCopy: true
        )
        picker.allowsMultipleSelection = false
        picker.shouldShowFileExtensions = true
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let onPick: (URL) -> Void

        init(onPick: @escaping (URL) -> Void) {
            self.onPick = onPick
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            guard let url = urls.first else { return }
            DispatchQueue.main.async {
                self.onPick(url)
            }
        }
    }
}
