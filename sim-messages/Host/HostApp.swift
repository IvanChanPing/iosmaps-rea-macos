import SwiftUI
import Contacts
import UIKit

/// HostApp — test host for MessagesProbe. Launched with "--setphoto" (sim-messages-remote, input contact_photo) it gives
/// the contact for +1 (888) 555-1212 a profile photo before Messages starts, so captures show a contact WITH a picture.
/// It updates the existing contact matching that number, or creates "John Appleseed" with it if none exists, then
/// uploads msgrc-hostphoto.txt (what it found/did) to the box. Status: compiles only in CI.
@main struct HostApp: App {
    @State private var status = "Messages probe host"
    var body: some Scene {
        WindowGroup {
            Text(status).task {
                guard ProcessInfo.processInfo.arguments.contains("--setphoto") else { return }
                status = await PhotoSetter.run()
            }
        }
    }
}

enum PhotoSetter {
    static let number = "+1 (888) 555-1212"

    static func photo() -> Data {
        let size = CGSize(width: 600, height: 600)
        let img = UIGraphicsImageRenderer(size: size).image { ctx in
            let colors = [UIColor(red: 0.98, green: 0.72, blue: 0.45, alpha: 1).cgColor,
                          UIColor(red: 0.86, green: 0.36, blue: 0.47, alpha: 1).cgColor] as CFArray
            let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1])!
            ctx.cgContext.drawLinearGradient(grad, start: .zero, end: CGPoint(x: 600, y: 600), options: [])
            let face = "🧑🏽" as NSString
            let attrs: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 380)]
            let s = face.size(withAttributes: attrs)
            face.draw(at: CGPoint(x: (600 - s.width) / 2, y: (600 - s.height) / 2 + 40), withAttributes: attrs)
        }
        return img.jpegData(compressionQuality: 0.9)!
    }

    static func run() async -> String {
        var log = "hostphoto \(Date())\n"
        let store = CNContactStore()
        do {
            let ok = try await store.requestAccess(for: .contacts)
            log += "access \(ok) status \(CNContactStore.authorizationStatus(for: .contacts).rawValue)\n"
            let keys: [CNKeyDescriptor] = [CNContactGivenNameKey as CNKeyDescriptor, CNContactFamilyNameKey as CNKeyDescriptor,
                                           CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactImageDataKey as CNKeyDescriptor]
            let pred = CNContact.predicateForContacts(matching: CNPhoneNumber(stringValue: number))
            let found = try store.unifiedContacts(matching: pred, keysToFetch: keys)
            log += "matches \(found.count): \(found.map { "\($0.givenName) \($0.familyName) photo=\($0.imageData != nil)" })\n"
            let req = CNSaveRequest()
            if found.isEmpty {
                let c = CNMutableContact()
                c.givenName = "John"; c.familyName = "Appleseed"
                c.phoneNumbers = [CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: number))]
                c.imageData = photo()
                req.add(c, toContainerWithIdentifier: nil)
                log += "created John Appleseed with photo\n"
            } else {
                for f in found {
                    let m = f.mutableCopy() as! CNMutableContact
                    m.imageData = photo()
                    req.update(m)
                    log += "updated \(f.givenName) \(f.familyName) with photo\n"
                }
            }
            try store.execute(req)
            let after = try store.unifiedContacts(matching: pred, keysToFetch: keys)
            log += "after: \(after.map { "\($0.givenName) \($0.familyName) photo=\($0.imageData != nil)" })\n"
        } catch {
            log += "ERROR \(error)\n"
        }
        print(log)
        await upload(log)
        return log
    }

    static func upload(_ text: String) async {
        let b = "hp\(UUID().uuidString)"
        var body = Data()
        body.append("--\(b)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"msgrc-hostphoto.txt\"\r\nContent-Type: text/plain\r\n\r\n".data(using: .utf8)!)
        body.append(text.data(using: .utf8)!)
        body.append("\r\n--\(b)--\r\n".data(using: .utf8)!)
        var req = URLRequest(url: URL(string: "https://204-168-163-118.sslip.io/vol-upload/upload")!)
        req.httpMethod = "POST"; req.timeoutInterval = 20
        req.setValue("multipart/form-data; boundary=\(b)", forHTTPHeaderField: "Content-Type")
        _ = try? await URLSession.shared.upload(for: req, from: body)
    }
}
