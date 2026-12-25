import Testing

@testable import Domain

struct RoomCallStateTests {
  @Test func peopleAreCountedOnceInTheOrderTheyCame() {
    let state = RoomCallState(isActive: true, participants: ["@b:x", "@a:x", "@b:x"])
    #expect(state.people == ["@b:x", "@a:x"])
  }

  @Test(arguments: [(false, false, false), (true, false, true), (false, true, true)])
  func aCallIsLiveWhenTheRoomHasOneOrTheDeviceIsInIt(room: Bool, own: Bool, live: Bool) {
    #expect(RoomCallState.isLive(hasRoomCall: room, isOwnCall: own) == live)
  }
}
