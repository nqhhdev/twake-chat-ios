import Foundation
import Testing

@testable import Domain

struct MutualRoomsTests {
  private final class Work: @unchecked Sendable {
    private let lock = NSLock()
    private var requests = 0
    private var scans = 0

    func request(_ rooms: [RoomInCommon]) -> [RoomInCommon] {
      lock.withLock { requests += 1 }
      return rooms
    }

    func scan(_ rooms: [RoomInCommon]) -> [RoomInCommon] {
      lock.withLock { scans += 1 }
      return rooms
    }

    var counts: (requests: Int, scans: Int) { lock.withLock { (requests, scans) } }
  }

  @Test func aServerWithMSC2666IsAskedOnceAndNotScanned() async {
    let work = Work()
    let lookup = MutualRoomsLookup()
    let shared = RoomInCommon(id: "!a:example.org", name: "A")
    let found = await lookup.rooms(
      with: "@bob:example.org", joined: ["!a:example.org"], supported: true,
      request: { work.request([shared]) }, scan: { work.scan([]) })
    #expect(found == [shared])
    #expect(work.counts == (1, 0))
  }

  @Test func anUnsupportedServerScansPastTheFirstThreeHundredRooms() async {
    let rooms = (1...301).map { index in
      MutualRoomCandidate(
        room: RoomInCommon(id: "!\(index):example.org", name: "Room \(index)"),
        isDirect: false, isSpace: false, isJoined: true, memberJoined: index == 301)
    }
    let found = MutualRoomScan.common(rooms)
    #expect(found.map(\.id) == ["!301:example.org"])
    let work = Work()
    let lookup = MutualRoomsLookup()
    let listed = await lookup.rooms(
      with: "@bob:example.org", joined: found.map(\.id), supported: false,
      request: { work.request([]) }, scan: { work.scan(found) })
    #expect(listed.map(\.id) == ["!301:example.org"])
    #expect(work.counts == (0, 1))
  }

  @Test func aSecondCallWithinFiveMinutesDoesNoWork() async {
    let work = Work()
    let lookup = MutualRoomsLookup()
    let now = ContinuousClock.now
    let joined = ["!a:example.org"]
    _ = await lookup.rooms(
      with: "@bob:example.org", joined: joined, now: now, supported: true,
      request: { work.request([RoomInCommon(id: "!a:example.org", name: "A")]) },
      scan: { work.scan([]) })
    _ = await lookup.rooms(
      with: "@bob:example.org", joined: joined, now: now.advanced(by: .seconds(299)),
      supported: true, request: { work.request([]) }, scan: { work.scan([]) })
    #expect(work.counts == (1, 0))
  }

  @Test func aMembershipChangeDropsTheCache() async {
    let work = Work()
    let lookup = MutualRoomsLookup()
    let now = ContinuousClock.now
    _ = await lookup.rooms(
      with: "@bob:example.org", joined: ["!a:example.org"], now: now, supported: false,
      request: { work.request([]) },
      scan: { work.scan([RoomInCommon(id: "!a:example.org", name: "A")]) })
    _ = await lookup.rooms(
      with: "@bob:example.org", joined: ["!a:example.org", "!b:example.org"],
      now: now.advanced(by: .seconds(10)), supported: false, request: { work.request([]) },
      scan: { work.scan([]) })
    #expect(work.counts == (0, 2))
  }

  @Test func aFailedMutualRoomsAnswerFallsBackToTheScan() async {
    let work = Work()
    let lookup = MutualRoomsLookup()
    _ = await lookup.rooms(
      with: "@bob:example.org", joined: [], supported: true, request: { nil },
      scan: { work.scan([RoomInCommon(id: "!a:example.org", name: "A")]) })
    #expect(work.counts == (0, 1))
  }

  @Test func theMutualRoomsBodyIsTheJoinedRoomIds() {
    let body = Data(#"{"joined":["!a:example.org","!b:example.org"]}"#.utf8)
    #expect(MutualRoomsResponse.roomIds(in: body) == ["!a:example.org", "!b:example.org"])
    #expect(MutualRoomsResponse.roomIds(in: Data(#"{"errcode":"M_UNRECOGNIZED"}"#.utf8)) == nil)
  }
}
