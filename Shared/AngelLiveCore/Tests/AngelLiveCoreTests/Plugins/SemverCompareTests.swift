import Testing
@testable import AngelLiveCore

@Suite("semverCompare")
struct SemverCompareTests {
    @Test("version components compare by normalized sign", arguments: [
        ("1.0.0", "1.0.0", 0),
        ("0.0.0", "0.0.0", 0),
        ("12.34.56", "12.34.56", 0),
        ("2.0.0", "1.0.0", 1),
        ("1.0.0", "2.0.0", -1),
        ("1.2.0", "1.1.0", 1),
        ("1.1.0", "1.2.0", -1),
        ("1.0.2", "1.0.1", 1),
        ("1.0.1", "1.0.2", -1),
        ("1", "1.0.0", 0),
        ("1.2", "1.2.0", 0),
        ("2", "1.9.9", 1),
        ("1.0.0", "1.0.abc", 0),
        ("abc.0.0", "0.0.0", 0),
        ("", "", 0),
        ("0.0.1", "", 1),
        ("2.0.7-beta.1", "2.0.6", 1),
        ("2.0.6", "2.0.7-beta.1", -1),
        ("2.0.7", "2.0.7-beta.1", 1),
        ("2.0.7-beta.1", "2.0.7", -1),
        ("2.0.7-beta.10", "2.0.7-beta.2", 1),
        ("2.0.7-alpha.1", "2.0.7-beta.1", -1),
        ("2.0.7+build.1", "2.0.7+build.2", 0)
    ])
    func comparison(lhs: String, rhs: String, expectedSign: Int) {
        #expect(semverCompare(lhs, rhs).signum() == expectedSign)
    }
}
