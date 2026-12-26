import Foundation
import Vision
import ImageIO

let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
let fm = FileManager.default
if let en = fm.enumerator(at:root,includingPropertiesForKeys:[.isRegularFileKey]) {
    for case let url as URL in en {
        let ext = url.pathExtension.lowercased()
        if ["png","jpeg","jpg","heic"].contains(ext) {
            do {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                try VNImageRequestHandler(url:url,options:[:]).perform([request])
                let lines = (request.results ?? []).compactMap{ $0.topCandidates(1).first?.string }
                print("IMAGE \(url.lastPathComponent): \(lines.joined(separator:" | "))")
            } catch { print("OCR unavailable for \(url.lastPathComponent): \(error)") }
        } else if ["txt","log","json"].contains(ext),
                  let content = try? String(contentsOf:url,encoding:.utf8) {
            let lines = content.split(separator:"\n").filter { $0.contains("theme.appearance") || $0.contains("Theme Editor") || $0.contains("appearance.dismissThemeEditor") }
            if !lines.isEmpty { print("TEXT \(url.lastPathComponent):\n" + lines.prefix(20).joined(separator:"\n")) }
        }
    }
}
