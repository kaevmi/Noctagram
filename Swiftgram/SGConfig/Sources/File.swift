// Compatibility for upstream tools outside the Noctagram app target.
public let SG_BACKEND_ENABLED = false

public struct SGConfig {
    public let apiUrl = ""
    public let webappUrl = ""
    public let botUsername = ""
    public let publicKey: String? = nil
    public let iaps: [String] = []
}

public let SG_CONFIG = SGConfig()
