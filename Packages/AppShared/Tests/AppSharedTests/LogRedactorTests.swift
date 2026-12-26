import Testing

@testable import AppShared

struct LogRedactorTests {
  private static let head = "2026-12-26T10:00:00.000001Z  INFO matrix_sdk::client: "

  private func redacted(_ body: String) -> String? {
    LogRedactor.redact((Self.head + body)[...]).map { String($0.dropFirst(Self.head.count)) }
  }

  @Test(arguments: [
    ("display_name=Alice Martin", ["Alice", "Martin"]),
    ("Joined display_name=Some(Alice Martin)", ["Alice", "Martin"]),
    ("room name: Payroll Plans", ["Payroll", "Plans"]),
    ("topic=salaries for march", ["salaries", "march"]),
    ("opening /var/mobile/Containers/My Holiday.jpg now", ["var", "Holiday", "jpg"]),
    ("error=Server error: [500] Alice may not join", ["Alice"]),
    ("request failed, error: [403] Alice is banned", ["Alice"]),
    (#"a 12" ruler, name: "Alice Martin""#, ["Alice", "Martin", "ruler"]),
    (#"body: "he said \"meet me\"""#, ["meet", "said"]),
    ("body: 'meet me at noon'", ["meet", "noon"]),
    ("reaction 'thumbs up' added", ["thumbs"]),
    (#"body: "first line of the secret"#, ["first", "secret"]),
    ("connecting to 192.168.1.20:8448", ["192", "168"]),
    ("connecting to fe80::1ff:fe23:4567", ["fe80", "4567"]),
    ("use EsTc 5rr1 4QrN Lbsa dXbn 9Gqy", ["EsTc", "5rr1", "Lbsa", "9Gqy"]),
    ("got zXcVbNmAsDfGhJkLqWeR here", ["zXcVbNm"]),
    ("header Authorization: Bearer abcdef", ["abcdef"]),
    ("Bearer abcdef", ["abcdef"]),
    ("tokens syt_YWxp_abc mat_abc12 mar_def34 eyJhbGci.e30.sig", ["syt_", "mat_", "mar_", "eyJ"]),
    ("loading https://files.example.org/alice/cv.pdf", ["alice", "cv", "files"]),
    ("saved Alice-CV.pdf", ["Alice", "pdf"]),
    ("invite alice.martin@example.com failed", ["alice", "martin"]),
    (#"uri="https://m.example.org/_matrix/client/v3/user/x/rooms/y/tags/u.Payroll""#, ["Payroll"]),
    (#"uri="/_matrix/client/v3/directory/room/%23payroll%3Aexample.org?a=b""#, ["payroll", "a=b"]),
    ("sender Đặng", ["Đặng"]),
  ])
  func drops(body: String, secrets: [String]) throws {
    let result = try #require(redacted(body))
    for secret in secrets {
      #expect(!result.contains(secret), "\(result)")
    }
  }

  @Test(arguments: [
    "Got response status=200 response_size=1.2kB request_duration=35ms is_ok=true",
    #"Completing room join room_id="!abcdefgh:example.org" event_id=$abcdefghijklmnopqrstuvwx"#,
    #"Sending method=PUT user_id="@alice:example.org" device_id="ABCDEFGHIJ""#,
    "Couldn't load the store, retrying",
    #"uri="https://m.example.org/_matrix/client/v3/rooms/!a:example.org/messages""#,
    "Done | crates/matrix-sdk/src/client/mod.rs:12 | spans: sync_once{timeout=30} > send{num=1}",
    "send failed: ClientError | DebugLog.swift",
  ])
  func keeps(body: String) {
    #expect(redacted(body) == body)
  }

  @Test(arguments: [
    "and this is the second line of a quoted body",
    #"Martin, the plan is ready""#,
    "",
  ])
  func aLineWithoutTheTimeAndLevelIsDropped(line: String) {
    #expect(LogRedactor.redact(line[...]) == nil)
  }

  @Test func theSpansAreFilteredToo() throws {
    let result = try #require(
      redacted("Done | spans: join{alias=#payroll:example.org name=Alice Martin} > send"))
    #expect(result == "Done | spans: join{alias=… name=… …} > send")
  }
}
