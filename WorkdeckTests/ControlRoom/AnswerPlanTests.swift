import Testing
import Foundation
@testable import Workdeck

@Suite struct AnswerPlanTests {
    private func asked(_ name: String, options: Int = 3, several: Bool = false) -> AskedQuestion {
        AskedQuestion(header: nil, question: "Which \(name)?",
                      options: (1...options).map { AskedOption(label: "\(name) \($0)", detail: nil) },
                      allowsSeveral: several)
    }

    private func menu(_ q: AskedQuestion, index: Int, count: Int) -> QuestionMenu {
        QuestionMenu(question: q.question, options: q.options.map(\.label), allowsSeveral: q.allowsSeveral,
                     index: index, count: count)
    }

    private func expectQ(_ q: AskedQuestion, _ index: Int, _ count: Int) -> ChatStep {
        .expect(.question(index: index, count: count, asked: q))
    }

    /// A paste into the question's "Type something else", whose Enter waits until that question's menu still shows.
    private func pasteOther(_ text: String, _ q: AskedQuestion, _ index: Int, _ count: Int) -> ChatStep {
        .paste(text, into: .otherField(index: index, count: count, asked: q))
    }

    // MARK: Marks

    @Test func marksToggleAndMove() {
        var marks = AnswerMarks()
        marks.toggle(question: 0, option: 1, allowsSeveral: false)
        marks.toggle(question: 0, option: 2, allowsSeveral: false)
        #expect(marks.chosen[0] == [2])
        marks.toggle(question: 0, option: 2, allowsSeveral: false)
        #expect(marks.chosen[0].isEmpty)
        marks.toggle(question: 1, option: 3, allowsSeveral: true)
        marks.toggle(question: 1, option: 1, allowsSeveral: true)
        #expect(Set(marks.chosen[1]) == [1, 3])
        marks.toggle(question: 1, option: 3, allowsSeveral: true)
        #expect(marks.chosen[1] == [1])
    }

    @Test func submitNeedsEveryQuestionAndEveryOtherText() {
        let qs = [asked("a"), asked("b")]
        var marks = AnswerMarks()
        #expect(!marks.isComplete(for: qs))
        marks.toggle(question: 0, option: 1, allowsSeveral: false)
        #expect(!marks.isComplete(for: qs))
        marks.toggle(question: 1, option: 4, allowsSeveral: false)
        #expect(!marks.isComplete(for: qs))
        marks.other[1] = "  \n"
        #expect(!marks.isComplete(for: qs))
        marks.other[1] = "mine"
        #expect(marks.isComplete(for: qs))
        #expect(AnswerPlan.question(qs, marks: AnswerMarks()).isEmpty)
    }

    // MARK: Questions

    @Test func oneSingleChoice() {
        let q = asked("a")
        var m = AnswerMarks(); m.toggle(question: 0, option: 2, allowsSeveral: false)
        #expect(AnswerPlan.question([q], marks: m) == [expectQ(q, 0, 1), .keys(["2"])])
    }

    @Test func oneSingleChoiceOther() {
        let q = asked("a")
        var m = AnswerMarks(); m.toggle(question: 0, option: 4, allowsSeveral: false); m.other[0] = "text"
        #expect(AnswerPlan.question([q], marks: m) == [expectQ(q, 0, 1), .keys(["4"]), pasteOther("text", q, 0, 1)])
    }

    @Test func oneSeveralChoice() {
        let q = asked("a", several: true)
        var m = AnswerMarks()
        m.toggle(question: 0, option: 3, allowsSeveral: true); m.toggle(question: 0, option: 1, allowsSeveral: true)
        // Each digit on its own: Claude Code 2.1.352 takes two digits that arrive together as typed text, and neither
        // marks its option.
        #expect(AnswerPlan.question([q], marks: m) == [
            expectQ(q, 0, 1), .keys(["1"]), .keys(["3"]), .keys(["Down", "Down", "Down", "Down", "Enter"])])
    }

    @Test func oneSeveralChoiceWithOther() {
        let q = asked("a", options: 2, several: true)
        var m = AnswerMarks()
        m.toggle(question: 0, option: 2, allowsSeveral: true)
        m.toggle(question: 0, option: 3, allowsSeveral: true); m.other[0] = "more"
        #expect(AnswerPlan.question([q], marks: m) == [
            expectQ(q, 0, 1), .keys(["2"]), .keys(["Down", "Down"]), pasteOther("more", q, 0, 1), .keys(["Enter"])])
    }

    @Test func otherOnlyInSeveralChoice() {
        let q = asked("a", options: 2, several: true)
        var m = AnswerMarks(); m.toggle(question: 0, option: 3, allowsSeveral: true); m.other[0] = "x"
        #expect(AnswerPlan.question([q], marks: m) == [
            expectQ(q, 0, 1), .keys(["Down", "Down"]), pasteOther("x", q, 0, 1), .keys(["Enter"])])
    }

    @Test func twoQuestions() {
        let a = asked("a"), b = asked("b", several: true)
        var m = AnswerMarks()
        m.toggle(question: 0, option: 1, allowsSeveral: false)
        m.toggle(question: 1, option: 2, allowsSeveral: true)
        #expect(AnswerPlan.question([a, b], marks: m) == [
            expectQ(a, 0, 2), .keys(["1"]),
            expectQ(b, 1, 2), .keys(["2"]), .keys(["Right"]),
            .expect(.review(count: 2)), .keys(["1"])])
    }

    @Test func otherInFirstOfTwo() {
        let a = asked("a"), b = asked("b")
        var m = AnswerMarks()
        m.toggle(question: 0, option: 4, allowsSeveral: false); m.other[0] = "own"
        m.toggle(question: 1, option: 3, allowsSeveral: false)
        #expect(AnswerPlan.question([a, b], marks: m) == [
            expectQ(a, 0, 2), .keys(["4"]), pasteOther("own", a, 0, 2),
            expectQ(b, 1, 2), .keys(["3"]),
            .expect(.review(count: 2)), .keys(["1"])])
    }

    @Test func ambiguousMarksGiveNoPlan() {
        let single = asked("a"), several = asked("b", several: true)
        var m = AnswerMarks(); m.chosen = [[1, 2]]
        #expect(AnswerPlan.question([single], marks: m).isEmpty)
        m.chosen = [[2, 4]]; m.other[0] = "text"
        #expect(AnswerPlan.question([single], marks: m).isEmpty)
        m.chosen = [[1, 1]]
        #expect(AnswerPlan.question([several], marks: m).isEmpty)
        m.chosen = [[1, 2]]
        #expect(!AnswerPlan.question([several], marks: m).isEmpty)
    }

    @Test func aDigitIsOneKey() {
        let big = asked("a", options: 9)
        var m = AnswerMarks(); m.chosen = [[1]]
        #expect(AnswerPlan.question([big], marks: m).isEmpty)
        let menu = PermissionMenu(yes: 1, alwaysRule: nil, always: 10, no: 11)
        #expect(AnswerPlan.permission(menu, choice: .yes).isEmpty)
        #expect(AnswerPlan.permission(PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 10), choice: .no).isEmpty)
    }

    // MARK: Permissions

    @Test func permissionChoices() {
        let menu = PermissionMenu(yes: 1, alwaysRule: "git *", always: 2, no: 3)
        #expect(AnswerPlan.permission(menu, choice: .yes) == [.expect(.permission(menu)), .keys(["1"])])
        #expect(AnswerPlan.permission(menu, choice: .always) == [.expect(.permission(menu)), .keys(["2"])])
        #expect(AnswerPlan.permission(menu, choice: .no) == [.expect(.permission(menu)), .keys(["3"])])
        let plain = PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 2)
        #expect(AnswerPlan.permission(plain, choice: .always).isEmpty)
        #expect(AnswerPlan.permission(plain, choice: .autoMode).isEmpty)
        // Yes and switch the chat to auto mode (Claude Code 2.1.352's choice): its own digit.
        let auto = PermissionMenu(yes: 1, alwaysRule: "git *", always: 2, autoMode: 3, no: 4)
        #expect(AnswerPlan.permission(auto, choice: .autoMode) == [.expect(.permission(auto)), .keys(["3"])])
        #expect(AnswerPlan.permission(auto, choice: .no) == [.expect(.permission(auto)), .keys(["4"])])
        #expect(AnswerPlan.permission(PermissionMenu(yes: 1, alwaysRule: nil, always: nil, autoMode: 10, no: 11), choice: .yes).isEmpty)
    }

    // MARK: Expectations

    @Test func expectationMatching() {
        let q = asked("a")
        let m = menu(q, index: 1, count: 2)
        #expect(ScreenExpectation.question(index: 1, count: 2, asked: q).matches(.question(m)))
        #expect(!ScreenExpectation.question(index: 0, count: 2, asked: q).matches(.question(m)))
        #expect(!ScreenExpectation.question(index: 1, count: 3, asked: q).matches(.question(m)))
        #expect(!ScreenExpectation.question(index: 1, count: 2, asked: asked("z")).matches(.question(m)))
        #expect(!ScreenExpectation.question(index: 1, count: 2, asked: q).matches(.promptEmpty))
        #expect(ScreenExpectation.review(count: 2).matches(.review(QuestionReview(count: 2, unanswered: 0))))
        #expect(!ScreenExpectation.review(count: 2).matches(.review(QuestionReview(count: 2, unanswered: 1))))
        #expect(!ScreenExpectation.review(count: 3).matches(.review(QuestionReview(count: 2, unanswered: 0))))
        let p = PermissionMenu(yes: 1, alwaysRule: nil, always: nil, no: 2, shown: ["x"])
        #expect(ScreenExpectation.permission(p).matches(.permission(p)))
        var other = p; other.shown = ["y"]
        #expect(!ScreenExpectation.permission(p).matches(.permission(other)))
        #expect(ScreenExpectation.promptEmpty.matches(.promptEmpty))
        #expect(!ScreenExpectation.promptEmpty.matches(.promptWithDraft))
        #expect(!ScreenExpectation.promptEmpty.matches(.unknown))
    }

    // MARK: Privacy

    @Test func descriptionsLeaveTextOut() {
        let q = asked("secretlabel")
        var m = AnswerMarks(); m.toggle(question: 0, option: 4, allowsSeveral: false); m.other[0] = "typedsecret"
        let things: [Any] = [m, ChatStep.paste("typedsecret", into: .otherField(index: 0, count: 1, asked: q)),
                             PasteField.otherField(index: 0, count: 1, asked: q), ChatStep.keys(["2"]),
                             ChatStep.expect(.question(index: 0, count: 1, asked: q)),
                             ScreenExpectation.question(index: 0, count: 1, asked: q), ScreenExpectation.promptEmpty]
        for thing in things {
            let text = "\(thing) \(String(reflecting: thing))"
            #expect(!text.contains("typedsecret") && !text.contains("secretlabel") && !text.contains("Which"))
            #expect(Mirror(reflecting: thing).children.isEmpty)
        }
    }
}
