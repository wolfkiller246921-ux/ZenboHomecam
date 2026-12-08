import Foundation

/// Fixed local mock identities from `mock_all.py`.
/// These are not ASUS production credentials and must not be reused outside the fake cloud.
enum FakeCloudIdentity {
    static let cusId = "LOCAL-CUSID-0001"
    static let robotUID = "ZSERIAL001"
    static let userTicket = "LOCAL-TICKET-0001"
    static let robotTicket = "LOCAL-TICKET-ZROBOT-0001"
    static let email = "a@b.com"
    static let userUUID = "USER001"
    static let nickname = "Admin"
    /// Phone-side value from `/api/RtcUids/register` when the path does not contain
    /// `com.asus.robot.communicator`. The robot gets a different cusId on that path.
    static let phoneJwToken = "LOCAL-JWTOKEN"
}
