import CoreImage
import Foundation
import ImageIO
import Security

struct Pair: Codable, Equatable {
  let url: URL
  var token: String

  // Use only the selected image, and bound the raster a large phone photo
  // can allocate. Keep the decoded secret out of the system URL handler.
  static func invitation(in data: Data) -> String? {
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 2048,
    ]
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary),
          let reader = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh]) else { return nil }
    let codes = reader.features(in: CIImage(cgImage: image)).compactMap { ($0 as? CIQRCodeFeature)?.messageString }
    guard codes.count == 1, Pair(codes[0], key: "") != nil else { return nil }
    return codes[0]
  }

  init?(_ input: String, key: String) {
    var address = input.trimmingCharacters(in: .whitespacesAndNewlines)
    var secret = key.trimmingCharacters(in: .whitespacesAndNewlines)
    if let link = URLComponents(string: address), link.scheme == "aeq", link.host == "pair" {
      address = link.queryItems?.first { $0.name == "url" }?.value ?? ""
      secret = link.queryItems?.first { $0.name == "token" }?.value ?? ""
    }
    guard let url = URL(string: address), let host = url.host, !host.isEmpty,
      url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
      url.scheme == "https" || (url.scheme == "http" && host.lowercased().hasSuffix(".local")),
      secret.utf8.count == 64, secret.allSatisfy({ $0.isHexDigit })
    else { return nil }
    self.url = url
    token = secret
  }
  static let query: [String: Any] = [
    kSecClass as String: kSecClassGenericPassword,
    kSecAttrService as String: "AEQ Stream", kSecAttrAccount as String: "pairedMac",
  ]
  static func load() -> Pair? {
    var q = query
    q[kSecReturnData as String] = true
    var item: CFTypeRef?
    guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let bytes = item as? Data
    else { return nil }
    return try? JSONDecoder().decode(Pair.self, from: bytes)
  }
  func save() -> Bool {
    guard let data = try? JSONEncoder().encode(self) else { return false }
    let fields = [
      kSecValueData as String: data as Any,
      kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as Any,
    ]
    let result = SecItemUpdate(Self.query as CFDictionary, fields as CFDictionary)
    if result == errSecItemNotFound {
      return SecItemAdd(Self.query.merging(fields) { _, v in v } as CFDictionary, nil)
        == errSecSuccess
    }
    return result == errSecSuccess
  }
}
