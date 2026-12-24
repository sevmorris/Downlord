import Foundation

public enum PartName {
    /// Takes the last path component only, so a name from the server can't leave the folder.
    public static func safe(_ name: String?) -> String? {
        guard let name else { return nil }
        var last = (name as NSString).lastPathComponent
            .components(separatedBy: CharacterSet(charactersIn: "/:\\").union(.controlCharacters)).joined(separator: "-")
        while last.hasPrefix(".") { last.removeFirst() }
        return last.isEmpty ? nil : last
    }
}
