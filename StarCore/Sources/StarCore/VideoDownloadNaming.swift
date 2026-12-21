import Foundation

public enum VideoDownloadNaming {
    public static func suggestedName(contentDisposition: String?, finalURL: URL,
                                     contentType: String?) -> String {
        var plain: String?
        // Consume quoted parameters as units so embedded semicolons aren't delimiters.
        let parameter = #/;\s*([^=;\s]+)\s*=\s*(?:"((?:\\.|[^"\\])*)"|([^;]*))/#
        for match in (contentDisposition ?? "").matches(of: parameter) {
            let value = String(match.2 ?? match.3 ?? "").trimmingCharacters(in: .whitespaces)
            switch match.1.lowercased() {
            case "filename*":
                let fields = value.split(separator: "'", maxSplits: 2, omittingEmptySubsequences: false)
                if fields.count == 3, fields[0].lowercased() == "utf-8",
                   let name = bareName(String(fields[2]).removingPercentEncoding) {
                    return name
                }
            case "filename":
                plain = bareName(value)
            default: break
            }
        }
        return plain ?? bareName(finalURL.lastPathComponent) ?? "video"
    }

    private static func bareName(_ value: String?) -> String? {
        // String.sanitized permits slashes for paths. Remove directories first.
        guard let last = value?.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last else {
            return nil
        }
        let name = String(last).replacingOccurrences(of: "..", with: "").sanitized
        return name.isEmpty || name == "." ? nil : name
    }

    public static func extensionFor(name: String, contentType: String?,
                                    ffprobeFormatName: String?) -> String? {
        let ext = (name as NSString).pathExtension.lowercased()
        if videoFileExtensions.contains(ext) { return ext }
        let mime = contentType?.components(separatedBy: ";").first?
            .trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch ffprobeFormatName {
        case "mov,mp4,m4a,3gp,3g2,mj2": return mime == "video/quicktime" ? "mov" : "mp4"
        case "matroska,webm": return "mkv"
        case "avi": return "avi"
        case "mpeg", "mpegts": return "mpg"
        default: break
        }
        switch mime {
        case "video/mp4": return "mp4"
        case "video/quicktime": return "mov"
        case "video/x-matroska", "video/webm": return "mkv"
        case "video/x-msvideo": return "avi"
        case "video/mpeg": return "mpg"
        default: return nil
        }
    }

    public static func uniquePath(directory: String, baseName: String, fileExtension: String) -> String {
        let files = FileManager.default
        var number = 1
        while true {
            let suffix = number == 1 ? "" : " (\(number))"
            let filename = "\(baseName)\(suffix).\(fileExtension)"
            let path = (directory as NSString).appendingPathComponent(filename)
            if !files.fileExists(atPath: path) && !files.fileExists(atPath: path + ".partial") {
                return path
            }
            number += 1
        }
    }
}
