// Compiled inside FreefallClient to expose its internal overlay clock.
extension DrawOverlayController {
    public func advanceTern() { step(pointer: Displays.pointer, now: BuddyModel.now) }
}
