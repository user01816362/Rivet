import UIKit

@MainActor
enum RivetPasteboard {
    static func copy(_ text: String) {
        UIPasteboard.general.string = text
    }
}
