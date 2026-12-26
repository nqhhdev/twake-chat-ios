import Testing

@testable import AppShared

struct LogRedactorTests {
  @Test(arguments: [
    (
      #"inviter: Some(RoomMember { display_name: Some("Alice Martin"), name: "Bob" })"#,
      #"inviter: Some(RoomMember { display_name: Some("…"), name: "…" })"#
    ),
    (#"react{key="👍" room_id="!abc:example.org"}"#, #"react{key="…" room_id="!abc:example.org"}"#),
    (#"body: "he said \"hi\" to me", ok"#, #"body: "…", ok"#),
    (#"name: "cut off"#, #"name: "…"#),
    (#"user_id="@alice:example.org""#, #"user_id="@alice:example.org""#),
    (#"name="@work""#, #"name="…""#),
    (
      #"uri="https://m.example.org/_matrix/client/v3/directory/room/%23payroll%3Aexample.org""#,
      #"uri="https://m.example.org/_matrix/client/v3/directory/room/…""#
    ),
    (
      "GET https://m.example.org/_matrix/sync?pos=12&token=abc done",
      "GET https://m.example.org/_matrix/sync done"
    ),
    ("alias=#payroll:example.org done", "alias=… done"),
    ("token syt_YWxpY2U_abc_123 and eyJhbGciOi.e30.sig", "token … and …"),
    ("invite alice.martin@example.com failed", "invite … failed"),
    ("status=200 response_size=1.2kB request_id=4", "status=200 response_size=1.2kB request_id=4"),
  ])
  func redacts(line: String, expected: String) {
    #expect(LogRedactor.redact(line[...]) == expected)
  }
}
