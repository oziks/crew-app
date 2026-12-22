import Foundation

// Crew on the user's phone (engine/phone.mjs): whether its servers listen on the Wi-Fi, where, the phones paired, and a
// pairing code. The settings' "Téléphone" page.
public struct PhoneState: Decodable, Equatable, Sendable {
  public struct Phone: Decodable, Equatable, Sendable, Identifiable {
    public var id: Int
    public var name: String
    public var pairedAt: String
    public var seenAt: String?
    public var notifies: Bool?
    enum CodingKeys: String, CodingKey { case id, name, notifies, pairedAt = "paired_at", seenAt = "seen_at" }
  }
  public var on: Bool
  public var error: String?
  public var appURL: String?
  public var setupURL: String?
  public var address: String?
  public var phones: [Phone]
  enum CodingKeys: String, CodingKey { case on, error, address, phones, appURL = "app_url", setupURL = "setup_url" }
  public init(on: Bool = false, error: String? = nil, appURL: String? = nil, setupURL: String? = nil, address: String? = nil, phones: [Phone] = []) {
    self.on = on; self.error = error; self.appURL = appURL; self.setupURL = setupURL; self.address = address; self.phones = phones
  }
}

public struct PhoneCode: Decodable, Equatable, Sendable {
  public var code: String
  public var expiresAt: String
  public var setupURL: String
  enum CodingKeys: String, CodingKey { case code, expiresAt = "expires_at", setupURL = "setup_url" }

  public var expires: Date? {
    let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.date(from: expiresAt)
  }
}
