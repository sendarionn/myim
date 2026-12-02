import Testing
@testable import MyIMECore

@Suite
struct TimeRailArrowMoveTests {
    private func press(
        _ keyCode: UInt16,
        times: Int,
        shift: Bool = false,
        option: Bool = false,
        on state: inout TimeInputState
    ) {
        let move = TimeRailArrowMove(keyCode: keyCode, shift: shift, option: option)!
        for _ in 0..<times { state.move(move.handle, by: move.delta) }
    }

    private func oneOClock() -> TimeInputState {
        TimeInputState(time: TimeSelectionState(hour: 13, minute: 0)!)
    }

    @Test
    func modifiersChooseTheKnobAndTheStep() {
        #expect(TimeRailArrowMove(keyCode: 124, shift: false, option: false)
            == TimeRailArrowMove(forward: true, shift: false, option: false))
        let cases: [(UInt16, Bool, Bool, TimeInputState.Handle, Int)] = [
            (124, false, false, .upper, 5),
            (123, false, false, .upper, -5),
            (125, true, false, .lower, 5),
            (126, true, false, .lower, -5),
            (124, false, true, .upper, 30),
            (126, false, true, .upper, -30),
            (125, true, true, .lower, 30),
            (123, true, true, .lower, -30)
        ]
        for (keyCode, shift, option, handle, delta) in cases {
            let move = TimeRailArrowMove(keyCode: keyCode, shift: shift, option: option)
            #expect(move?.handle == handle)
            #expect(move?.delta == delta)
        }
        #expect(TimeRailArrowMove(keyCode: 48, shift: true, option: false) == nil)
    }

    @Test
    func shiftRightTwelveTimesMakesAnHourFromOneOClock() {
        var state = oneOClock()
        press(124, times: 12, shift: true, on: &state)
        #expect(state.rangeSelection == TimeRangeSelection(start: 13 * 60, end: 14 * 60))
    }

    @Test
    func shiftOptionRightTwiceMakesAnHourFromOneOClock() {
        var state = oneOClock()
        press(124, times: 2, shift: true, option: true, on: &state)
        #expect(state.rangeSelection == TimeRangeSelection(start: 13 * 60, end: 14 * 60))
    }

    /// The upper knob stays while the lower moves, and both go either way
    @Test
    func eachKnobMovesBothWaysWithoutMovingTheOther() {
        var state = oneOClock()
        press(124, times: 2, shift: true, option: true, on: &state)
        press(123, times: 1, shift: true, on: &state)
        #expect(state.minutes(of: .upper) == 13 * 60)
        #expect(state.minutes(of: .lower) == 13 * 60 + 55)
        press(124, times: 1, option: true, on: &state)
        press(123, times: 1, on: &state)
        #expect(state.minutes(of: .upper) == 13 * 60 + 25)
        #expect(state.minutes(of: .lower) == 13 * 60 + 55)
        #expect(state.rangeSelection == TimeRangeSelection(start: 13 * 60 + 25, end: 13 * 60 + 55))
    }

    /// Plain and Option arrows move a single time without making a range
    @Test
    func theUpperKnobMovesASingleTime() {
        var state = oneOClock()
        press(124, times: 1, option: true, on: &state)
        press(126, times: 1, on: &state)
        #expect(state.timeSelection == TimeSelectionState(hour: 13, minute: 25))
    }

    @Test
    func stepsStopAtTheEndsOfTheDay() {
        var state = TimeInputState(time: TimeSelectionState(hour: 23, minute: 50)!)
        press(125, times: 1, shift: true, option: true, on: &state)
        #expect(state.minutes(of: .lower) == 24 * 60)
        press(124, times: 1, option: true, on: &state)
        #expect(state.minutes(of: .upper) == 24 * 60)

        var early = TimeInputState(time: TimeSelectionState(hour: 0, minute: 10)!)
        press(123, times: 1, option: true, on: &early)
        #expect(early.timeSelection == TimeSelectionState(hour: 0, minute: 0))
    }
}
