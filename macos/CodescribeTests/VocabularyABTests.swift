import XCTest
@testable import Codescribe

final class VocabularyABTests: XCTestCase {
  func testURLWhitelistAndLabGate() {
    func sample(_ raw: String, lab: Bool = true) -> UInt32? {
      VocabularyABRequest.sample(from: URL(string: raw)!, labEnabled: lab)
    }
    XCTAssertEqual(sample("x9bus://lab/vocabulary-ab?sample=30"), 30)
    XCTAssertEqual(sample("x9bus://lab/vocabulary-ab?output=/tmp/evil&sample=2"), 2)
    XCTAssertEqual(sample("x9bus://lab/vocabulary-ab"), 30)
    XCTAssertNil(sample("x9bus://lab/vocabulary-ab?sample=30", lab: false))
    for raw in [
      "https://lab/vocabulary-ab", "x9bus://other/vocabulary-ab",
      "x9bus://lab/record", "x9bus://user@lab/vocabulary-ab",
      "x9bus://lab:42/vocabulary-ab", "x9bus://lab/vocabulary-ab#x",
      "x9bus://lab/vocabulary-ab?sample=1", "x9bus://lab/vocabulary-ab?sample=101",
      "x9bus://lab/vocabulary-ab?sample=-2", "x9bus://lab/vocabulary-ab?sample=",
      "x9bus://lab/vocabulary-ab?sample", "x9bus://lab/vocabulary-ab?sample=2&sample=30",
    ] {
      XCTAssertNil(sample(raw), raw)
    }
  }

  @MainActor
  func testOneJobAtATimeAndReopensAfterCompletion() async {
    let channel = AsyncStream<Void>.makeStream()

    let action = VocabularyABAction { sample in
      XCTAssertEqual(sample, 30)

      for await _ in channel.stream { break }
    }
    let url = URL(string: "x9bus://lab/vocabulary-ab?sample=30")!
    XCTAssertFalse(action.receive(url, labEnabled: false))
    XCTAssertTrue(action.receive(url, labEnabled: true))
    XCTAssertFalse(action.receive(url, labEnabled: true))
    channel.continuation.finish()
    await action.job?.value
    XCTAssertTrue(action.receive(url, labEnabled: true))
  }
}
