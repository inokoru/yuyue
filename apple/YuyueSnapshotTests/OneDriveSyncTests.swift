#if os(macOS)
import Foundation
import Testing
import YuyueCore
@testable import Yuyue

@MainActor
struct OneDriveSyncTests {
    @Test func `OneDrive core normalizes client IDs, builds URLs, and plans 320 KiB chunks`() throws {
        #expect(
            onedriveNormalizeClientId(raw: "  A1B2C3D4-E5F6-4789-ABCD-0123456789EF ")
                == "a1b2c3d4-e5f6-4789-abcd-0123456789ef"
        )
        #expect(onedriveNormalizeClientId(raw: "$(ONEDRIVE_CLIENT_ID)") == nil)
        #expect(onedriveNormalizeClientId(raw: "") == nil)
        #expect(OneDriveAuth.clientID == "77196afa-1b5d-42db-aea4-fa564c8161c7")

        let authURL = try onedriveAuthorizeUrl(
            clientId: "11111111-2222-3333-4444-555555555555",
            redirectUri: OneDriveAuth.redirectURI,
            codeChallenge: "pkce-challenge",
            state: "state-123"
        )
        #expect(authURL.contains("Files.ReadWrite.AppFolder"))
        #expect(authURL.contains("offline_access"))
        #expect(authURL.contains("code_challenge_method=S256"))

        let itemURL = try onedriveItemUrl(name: "dev:1.yuyue-sync.json", suffix: "/content")
        #expect(itemURL.hasSuffix("/me/drive/special/approot:/dev%3A1.yuyue-sync.json:/content"))

        let childrenURL = onedriveChildrenUrl(nextLink: nil)
        #expect(childrenURL.contains("/me/drive/special/approot/children?"))
        #expect(onedriveChildrenUrl(nextLink: "https://graph.microsoft.com/v1.0/next") == "https://graph.microsoft.com/v1.0/next")

        let ranges = onedriveUploadRanges(fileSize: 5_000_000, chunkSize: OneDriveAuth.defaultChunkSize)
        #expect(ranges.count == 2)
        #expect(ranges[0].contentRange == "bytes 0-3276799/5000000")
        #expect(ranges[1].contentRange == "bytes 3276800-4999999/5000000")
    }

    @Test func `OneDrive core parses children pages, upload sessions, user emails, and typed errors`() throws {
        let json = """
        {
          "value": [
            { "id": "dir-1", "name": "IgnoredFolder", "folder": { "childCount": 1 } },
            {
              "id": "f-1",
              "name": "abc.yuyue-sync.json",
              "eTag": "\\"etag-1\\"",
              "lastModifiedDateTime": "2026-12-25T02:00:00Z",
              "size": 512,
              "file": { "hashes": { "quickXorHash": "hash-abc" } }
            }
          ],
          "@odata.nextLink": "https://graph.microsoft.com/v1.0/me/drive/special/approot/children?$skiptoken=p2"
        }
        """
        let page = try onedriveParseList(json: json)
        #expect(page.items.count == 1)
        #expect(page.items[0].name == "abc.yuyue-sync.json")
        #expect(page.items[0].tag == "hash-abc|2026-12-25T02:00:00Z|512")
        #expect(page.nextLink?.contains("$skiptoken=p2") == true)

        let uploadURL = try onedriveParseUploadSession(json: #"{"uploadUrl":"https://api.onedrive.com/rup/u1"}"#)
        #expect(uploadURL == "https://api.onedrive.com/rup/u1")

        #expect(onedriveParseUserEmail(json: #"{"mail":"reader@outlook.com","userPrincipalName":"upn@live.com"}"#) == "reader@outlook.com")
        #expect(onedriveParseUserEmail(json: #"{"userPrincipalName":"upn@live.com"}"#) == "upn@live.com")

        let quota = onedriveParseError(status: 507, body: #"{"error":{"code":"quotaLimitExceeded","message":"full"}}"#)
        #expect(quota.kind == .quotaExceeded)
        #expect(Sync.message(for: SyncError.oneDrive(quota)) == String(localized: "OneDrive 云端空间不足"))

        let throttled = onedriveParseError(status: 429, body: #"{"error":{"code":"activityLimitReached","message":"slow down"}}"#)
        #expect(throttled.kind == .rateLimited)
        #expect(Sync.message(for: SyncError.oneDrive(throttled)) == String(localized: "OneDrive 请求过于频繁，请稍后重试"))

        let signedOut = onedriveParseError(status: 401, body: #"{"error":{"code":"InvalidAuthenticationToken","message":"expired"}}"#)
        #expect(signedOut.kind == .signedOut)
        #expect(Sync.message(for: SyncError.oneDriveSignedOut) == String(localized: "OneDrive 账号授权已失效，请重新登录"))
    }
}
#endif
