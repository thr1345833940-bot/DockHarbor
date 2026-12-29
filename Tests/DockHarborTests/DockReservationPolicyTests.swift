import Testing
@testable import DockHarbor

@Test func reservationRequiresCoverageOnEveryDisplay() {
    #expect(DockReservationPolicy.limitation(
        screenMode: .menuBarScreen, displayCount: 2, thickness: 40, barMayHide: false) == .multipleDisplays)
    #expect(DockReservationPolicy.limitation(
        screenMode: .menuBarScreen, displayCount: 1, thickness: 40, barMayHide: false) == nil)
    #expect(DockReservationPolicy.limitation(
        screenMode: .allScreens, displayCount: 2, thickness: 40, barMayHide: false) == nil)
    #expect(DockReservationPolicy.limitation(
        screenMode: .perDisplay, displayCount: 2, thickness: 40, barMayHide: false) == nil)
}

@Test func reservationFallsBackWhenBarIsThinOrHidden() {
    #expect(DockReservationPolicy.limitation(
        screenMode: .allScreens, displayCount: 1, thickness: 26, barMayHide: false) == .thinBar)
    #expect(DockReservationPolicy.limitation(
        screenMode: .allScreens, displayCount: 1, thickness: 32, barMayHide: false) == nil)
    #expect(DockReservationPolicy.limitation(
        screenMode: .allScreens, displayCount: 1, thickness: 40, barMayHide: true) == .hiddenBar)
}
