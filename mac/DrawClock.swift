// Compiled inside FreefallClient to expose its internal overlay clock.
extension DrawOverlayController {
    public func advanceSlipstream() { step(pointer: Displays.pointer, now: BuddyModel.now) }
}
