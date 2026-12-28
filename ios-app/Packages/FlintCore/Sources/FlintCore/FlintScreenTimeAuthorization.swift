#if canImport(FamilyControls)
import FamilyControls

public extension AuthorizationStatus {
    /// Both approvals allow Screen Time enforcement. This check never requests data access.
    /// Extension code handles an unhydrated .notDetermined separately.
    var flintAllowsScreenTime: Bool {
        if #available(iOS 26.4, *), self == .approvedWithDataAccess { return true }
        return self == .approved
    }
}
#endif
