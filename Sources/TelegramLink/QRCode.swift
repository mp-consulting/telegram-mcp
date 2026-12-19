#if canImport(CoreImage)
import CoreImage
import Foundation

/// The squares of a QR code.
public enum QRCode {
    /// Rows of modules, dark = true, without a margin.
    public static func matrix(_ text: String) -> [[Bool]] {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return [] }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("L", forKey: "inputCorrectionLevel")
        guard let image = filter.outputImage else { return [] }
        let extent = image.extent.integral
        let width = Int(extent.width)
        let height = Int(extent.height)
        guard width > 0, height > 0 else { return [] }
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        CIContext(options: [.useSoftwareRenderer: true]).render(
            image, toBitmap: &pixels, rowBytes: width * 4, bounds: extent, format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        let rows = (0..<height).map { y in (0..<width).map { x in pixels[(y * width + x) * 4] < 128 } }
        // Core Image adds a one-module margin.
        guard height > 2, width > 2 else { return rows }
        return rows[1..<(height - 1)].map { Array($0[1..<(width - 1)]) }
    }

    /// The code as text for a terminal, two modules per character row, with a quiet zone.
    public static func terminal(_ text: String) -> String {
        var rows = matrix(text)
        guard let width = rows.first?.count else { return "" }
        let margin = 2
        let blank = [Bool](repeating: false, count: width + margin * 2)
        rows = rows.map { [Bool](repeating: false, count: margin) + $0 + [Bool](repeating: false, count: margin) }
        rows = [blank, blank] + rows + [blank, blank]
        if rows.count % 2 == 1 { rows.append(blank) }
        var out = ""
        // Black on white, whatever the terminal's colours.
        for y in stride(from: 0, to: rows.count, by: 2) {
            out += "\u{1B}[30;107m"
            for x in 0..<rows[y].count {
                switch (rows[y][x], rows[y + 1][x]) {
                case (true, true): out += "█"
                case (true, false): out += "▀"
                case (false, true): out += "▄"
                case (false, false): out += " "
                }
            }
            out += "\u{1B}[0m\n"
        }
        return out
    }
}
#endif
