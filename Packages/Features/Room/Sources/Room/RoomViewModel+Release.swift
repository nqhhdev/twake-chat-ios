extension RoomViewModel {
  public var holdsNothingUnsaved: Bool {
    composerMode == .new && mentions.isEmpty && sendingParts == 0 && sendsInFlight == 0
      && !isPreparingText
      && unsentVoice == nil && pendingShare == nil && openedThread?.holdsNothingUnsaved != false
  }
}
