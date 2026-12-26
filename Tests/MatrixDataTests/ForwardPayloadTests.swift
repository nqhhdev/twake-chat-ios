import Foundation
import Testing

@testable import MatrixData

struct ForwardPayloadTests {
  private func payload(_ original: String, edit: String? = nil) throws -> [String: Any] {
    let content = try #require(
      ForwardPayload.content(originalJSON: original, latestEditJSON: edit))
    return try #require(
      try JSONSerialization.jsonObject(with: content.json) as? [String: Any])
  }

  @Test func aReplyLeavesTheQuotedTextBehind() throws {
    let content = try payload(
      #"""
      {"type":"m.room.message","content":{"msgtype":"m.text",
       "body":"> <@ann:hs> secret\n> more\n\nanswer",
       "formatted_body":"<mx-reply><blockquote>secret</blockquote></mx-reply>answer",
       "m.mentions":{"user_ids":["@ann:hs"]},
       "m.relates_to":{"m.in_reply_to":{"event_id":"$a"}}}}
      """#)
    #expect(content["body"] as? String == "answer")
    #expect(content["formatted_body"] as? String == "answer")
    #expect(content["m.relates_to"] == nil)
    #expect(content["m.mentions"] == nil)
  }

  @Test func anEditedMessageIsForwardedInItsLastVersion() throws {
    let content = try payload(
      #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"first"}}"#,
      edit: #"""
        {"content":{"body":"* last","m.new_content":{"msgtype":"m.text","body":"last"}}}
        """#)
    #expect(content["body"] as? String == "last")
  }

  @Test func aForwardedMeetingKeepsItsCard() throws {
    let content = try payload(
      #"{"type":"m.room.message","content":{"msgtype":"m.text","body":"x","app.twake.chat.meeting":{"title":"Sync"}}}"#
    )
    #expect((content["app.twake.chat.meeting"] as? [String: Any])?["title"] as? String == "Sync")
  }

  @Test func encryptedMediaKeepsItsKeys() throws {
    let content = try payload(
      #"""
      {"type":"m.room.message","content":{"msgtype":"m.image","body":"caption",
       "filename":"a.png","file":{"url":"mxc://a","key":{"k":"x"}},
       "app.twake.chat.batch":"b"}}
      """#)
    #expect((content["file"] as? [String: Any])?["key"] != nil)
    #expect(content["body"] as? String == "caption")
    #expect(content["app.twake.chat.batch"] == nil)
  }

  @Test func aDeletedMessageHasNothingToForward() {
    #expect(
      ForwardPayload.content(
        originalJSON: #"{"type":"m.room.message","content":{}}"#, latestEditJSON: nil) == nil)
    #expect(ForwardPayload.content(originalJSON: nil, latestEditJSON: nil) == nil)
  }

  @Test func anEncryptedEventThatWasNeverDecryptedIsRefused() {
    #expect(
      ForwardPayload.content(
        originalJSON:
          #"{"type":"m.room.encrypted","content":{"algorithm":"m.megolm.v1.aes-sha2","ciphertext":"x"}}"#,
        latestEditJSON: nil) == nil)
  }
}
