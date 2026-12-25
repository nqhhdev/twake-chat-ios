import Testing

@testable import Domain

struct ActivitySharingTests {
  @Test func anUnknownChoiceSendsNothingPublic() {
    let policy = ReceiptPolicy(sharesActivity: nil)
    #expect(!policy.sendsPublicReceipts)
    #expect(!policy.sendsTyping)
  }

  @Test(arguments: [true, false])
  func thePolicyFollowsTheChoice(shares: Bool) {
    let policy = ReceiptPolicy(sharesActivity: shares)
    #expect(policy.sendsPublicReceipts == shares)
    #expect(policy.sendsTyping == shares)
  }

  @Test(arguments: [true, false])
  func theWrittenContentReadsBack(shares: Bool) {
    let content = ActivitySharing.content(sharing: shares, merging: nil)
    #expect(ActivitySharing.shares(fromContent: content) == shares)
  }

  @Test func writingKeepsTheOtherKeys() {
    let content = ActivitySharing.content(sharing: false, merging: #"{"other":1}"#)
    #expect(content == #"{"other":1,"share_read_receipts_and_typing":false}"#)
  }

  @Test func contentWithoutTheKeyMeansShared() {
    #expect(ActivitySharing.shares(fromContent: "{}") == true)
    #expect(ActivitySharing.shares(fromContent: nil) == nil)
    #expect(ActivitySharing.shares(fromContent: "broken") == nil)
  }

  @Test func offWinsAndAnUnechoedOffAsksTheServer() {
    #expect(ActivitySharing.known(synced: false, saved: true) == false)
    #expect(ActivitySharing.known(synced: true, saved: false) == nil)
    #expect(ActivitySharing.known(synced: true, saved: nil) == true)
    #expect(ActivitySharing.known(synced: nil, saved: false) == false)
    #expect(ActivitySharing.known(synced: nil, saved: true) == true)
    #expect(ActivitySharing.known(synced: nil, saved: nil) == nil)
  }
}
