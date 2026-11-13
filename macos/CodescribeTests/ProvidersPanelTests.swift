import SwiftUI
import XCTest

@testable import Codescribe

/// Witnesses for provider-registry-v2 §F.7 (Swift side). Effects, not names:
/// what the lane picker lists after Add, what Remove does to a lane bound to
/// the removed row, and that no view-model path can write a vendor endpoint.
@MainActor
final class ProvidersPanelTests: XCTestCase {
  private static let localDraft = CsCustomProviderDraft(
    name: "My Local",
    wire: "responses",
    endpoint: "http://localhost:8080/v1/responses",
    apiKey: nil
  )

  /// Model over the mock bridge: custom rows and lane bindings live in `store`,
  /// and the sealed runtime lane is projected from that same store.
  private func makeModel(
    store: MockProviderStore = MockProviderStore(),
    configWrites: (((String, String)) -> Void)? = nil
  ) async -> SettingsViewModel {
    let engine = MockSettingsEngine(
      providerStore: store,
      updateConfigObserver: { configWrites?(($0, $1)) }
    )
    let model = SettingsViewModel(
      engine: engine, permissionProbe: MockPermissionProbe(),
      runtimeLlmLaneProvider: { store.runtimeLane($0) })
    model.refreshProviderAccess()
    await awaitCondition { !model.providerAccessPending }
    return model
  }

  /// Refresh feedback keeps its line in every state, so a `Refresh status`
  /// click never moves the cards below it (build 1986: one-frame tear from the
  /// spinner being inserted above the button).
  func testProviderAccessStatusSlotKeepsItsSizeAcrossStates() {
    var sizes: [CGSize] = []
    let states: [(Bool, Bool, Date?)] = [
      (false, false, nil), (true, false, nil), (false, true, nil), (true, true, nil),
      (false, false, Date()), (true, false, Date()), (false, true, Date()),
    ]
    for (accessPending, mutationPending, checkedAt) in states {
      let slot = ProviderAccessStatusSlot(
        accessPending: accessPending, mutationPending: mutationPending, checkedAt: checkedAt)
      let host = NSHostingView(rootView: slot.fixedSize())
      host.layoutSubtreeIfNeeded()
      sizes.append(host.fittingSize)
      XCTAssertEqual(host.fittingSize.height, ProviderAccessStatusSlot.height, accuracy: 0.5)
    }
    let heights = Set(sizes.map { ($0.height * 2).rounded() })
    XCTAssertEqual(heights.count, 1, "height must not depend on pending state: \(sizes)")
  }

  /// The receipt reads the clock time only; the spinner's copy wins while busy
  /// and the slot is silent before the first snapshot ever lands.
  func testProviderAccessStatusSlotShowsAReceiptOnlyWhenIdleAfterASnapshot() {
    XCTAssertFalse(
      ProviderAccessStatusSlot(accessPending: false, mutationPending: false, checkedAt: nil)
        .showsReceipt)
    XCTAssertFalse(
      ProviderAccessStatusSlot(accessPending: true, mutationPending: false, checkedAt: Date())
        .showsReceipt)
    XCTAssertFalse(
      ProviderAccessStatusSlot(accessPending: false, mutationPending: true, checkedAt: Date())
        .showsReceipt)
    XCTAssertTrue(
      ProviderAccessStatusSlot(accessPending: false, mutationPending: false, checkedAt: Date())
        .showsReceipt)
  }

  func testAddCustomProviderAppearsInLanePicker() async throws {
    let model = await makeModel()
    XCTAssertEqual(model.customProviders.map(\.id), [])

    try await model.addCustomProvider(Self.localDraft)
    await awaitCondition { !model.providerAccessPending }

    // The lane editor's Provider menu iterates `providers`: vendors first,
    // then custom rows in insertion order.
    XCTAssertEqual(model.providers.map(\.id).last, "custom:my-local")
    let custom = try XCTUnwrap(model.customProviders.first)
    XCTAssertEqual(custom.kind, "custom")
    XCTAssertEqual(custom.displayName, "My Local")
    XCTAssertEqual(custom.apiKeyAccount, "LLM_CUSTOM_MY_LOCAL_API_KEY")
    XCTAssertFalse(custom.keyRequired, "custom hosts are key-optional")

    model.setLaneProvider("custom:my-local", for: .formatting)
    let lane = model.llmLane(.formatting)
    XCTAssertEqual(lane.providerId, "custom:my-local")
    XCTAssertEqual(lane.providerDisplayName, "My Local")
    XCTAssertEqual(lane.resolvedEndpoint, "http://localhost:8080/v1/responses")
    XCTAssertTrue(lane.runtime.available, "no key required → available without a key")
  }

  func testRemoveCustomProviderInUseResetsLane() async throws {
    let store = MockProviderStore()
    let model = await makeModel(store: store)
    try await model.addCustomProvider(Self.localDraft)
    await awaitCondition { !model.providerAccessPending }
    model.setLaneProvider("custom:my-local", for: .assistive)
    XCTAssertEqual(model.llmLane(.assistive).providerId, "custom:my-local")
    XCTAssertNil(model.laneResetNotice)

    model.removeCustomProvider(id: "custom:my-local")
    await Task.yield()
    await awaitCondition { !model.providerMutationPending && !model.providerAccessPending }

    XCTAssertEqual(model.customProviders.map(\.id), [])
    XCTAssertEqual(
      model.llmLane(.assistive).providerId, "openai-responses",
      "the bound lane falls back to the default vendor")
    XCTAssertEqual(model.llmLane(.formatting).providerId, "openai-responses")
    XCTAssertEqual(
      model.laneResetNotice,
      "Assistive lane reset to the default vendor — the custom provider was removed"
    )
    XCTAssertNil(model.lastError)

    model.setLaneProvider("xai-responses", for: .assistive)
    XCTAssertNil(model.laneResetNotice, "the next lane edit clears the note")
  }

  func testVendorEndpointHasNoSetter() async throws {
    var writes: [(key: String, value: String)] = []
    let model = await makeModel { writes.append((key: $0.0, value: $0.1)) }

    // Vendor set is the contract (§B.3 adds Libraxis); ORDER is the registry's
    // and the UI must not re-sort it — first place is I1's call, not this test's.
    XCTAssertEqual(
      Set(model.vendorProviders.map(\.id)),
      [
        "libraxis-responses", "openai-responses", "xai-responses", "anthropic-messages",
        "google-gemini",
      ]
    )
    XCTAssertEqual(
      model.vendorProviders.map(\.id),
      CsProviderOption.sampleProviders.map(\.id),
      "the picker keeps availableProviders() order verbatim")
    for vendor in model.vendorProviders {
      XCTAssertEqual(vendor.kind, "vendor")
      XCTAssertTrue(vendor.keyRequired)
      model.setLaneProvider(vendor.id, for: .assistive)
      model.setLLMModel("model-x", for: .assistive)
      XCTAssertEqual(
        model.llmLane(.assistive).resolvedEndpoint, vendor.endpoint,
        "the lane's endpoint IS the vendor's factory endpoint")
    }

    try await model.addCustomProvider(Self.localDraft)
    await awaitCondition { !model.providerAccessPending }
    try await model.updateCustomProvider(
      id: "custom:my-local",
      CsCustomProviderDraft(
        name: "My Local", wire: "messages", endpoint: "http://localhost:9090/v1/messages",
        apiKey: nil)
    )
    await awaitCondition { !model.providerAccessPending }
    XCTAssertEqual(model.customProviders.first?.endpoint, "http://localhost:9090/v1/messages")
    model.removeCustomProvider(id: "custom:my-local")
    await Task.yield()
    await awaitCondition { !model.providerMutationPending && !model.providerAccessPending }

    XCTAssertFalse(
      writes.contains { $0.key.contains("ENDPOINT") },
      "no view-model path writes an endpoint config key: \(writes)")
    XCTAssertEqual(Set(writes.map(\.key)), ["LLM_ASSISTIVE_MODEL"])
  }

  func testCustomProviderFormSurfacesBridgeValidationError() async {
    let model = await makeModel()

    do {
      try await model.addCustomProvider(
        CsCustomProviderDraft(name: "   ", wire: "responses", endpoint: "https://x", apiKey: nil))
      XCTFail("empty name must be rejected")
    } catch { XCTAssertEqual(error as? MockProviderStore.Failure, .emptyName) }
    do {
      try await model.addCustomProvider(
        CsCustomProviderDraft(name: "Relay", wire: "messages", endpoint: "relay.local", apiKey: nil)
      )
      XCTFail("invalid endpoint must be rejected")
    } catch { XCTAssertEqual(error as? MockProviderStore.Failure, .invalidEndpoint("relay.local")) }
    await awaitCondition { !model.providerAccessPending }

    XCTAssertNil(model.lastError, "the form owns the message; no modal error")
    XCTAssertEqual(model.customProviders.count, 0)
  }

  func testKeyStatusMapsContractAccountsOnly() async {
    let status = CsKeyStatus(
      llmLibraxisApiKeySet: true,
      llmOpenaiApiKeySet: false,
      llmXaiApiKeySet: true,
      llmAnthropicApiKeySet: false,
      sttFileApiKeySet: true,
      sttLiveApiKeySet: false,
      githubTokenSet: false
    )
    XCTAssertTrue(status.isSet(account: "LLM_LIBRAXIS_API_KEY"))
    XCTAssertFalse(status.isSet(account: "LLM_OPENAI_API_KEY"))
    XCTAssertTrue(status.isSet(account: "LLM_XAI_API_KEY"))
    XCTAssertFalse(status.isSet(account: "LLM_ANTHROPIC_API_KEY"))
    XCTAssertTrue(status.isSet(account: "STT_FILE_API_KEY"))
    XCTAssertFalse(status.isSet(account: "STT_LIVE_API_KEY"))
    XCTAssertFalse(status.isSet(account: "GITHUB_TOKEN"))
    for legacy in [
      "LLM_API_KEY", "LLM_ASSISTIVE_API_KEY", "LLM_FORMATTING_API_KEY", "STT_API_KEY",
    ] {
      XCTAssertFalse(
        status.isSet(account: legacy), "\(legacy): retired account (D3 / stt-lanes-v1)")
    }
    let model = await makeModel()
    XCTAssertEqual(model.serviceKeyAccounts, ["GITHUB_TOKEN"])
    XCTAssertEqual(SettingsViewModel.keyLabel(for: "LLM_LIBRAXIS_API_KEY"), "Libraxis API key")
    XCTAssertEqual(SettingsViewModel.keyLabel(for: "STT_FILE_API_KEY"), "File transcription key")
    XCTAssertEqual(SettingsViewModel.keyLabel(for: "STT_LIVE_API_KEY"), "Live transcript key")
  }

  /// stt-lanes-v1 §F.7: Providers renders File then Live, each lane one atomic
  /// endpoint + key row, and a lane save writes ONLY that lane's wire key.
  func testSpeechToTextSectionRendersFileThenLiveAsAtomicRows() async throws {
    var writes: [(key: String, value: String)] = []
    let model = await makeModel { writes.append((key: $0.0, value: $0.1)) }
    _ = SpeechToTextSection(model: model)

    XCTAssertEqual(
      model.sttLanes.map(\.id), ["file", "live"], "sttLanes() order is the contract's")
    XCTAssertEqual(
      model.sttLanes.map(\.endpointWireKey), ["STT_FILE_ENDPOINT", "STT_LIVE_ENDPOINT"])
    XCTAssertEqual(model.sttLanes.map(\.keyAccount), ["STT_FILE_API_KEY", "STT_LIVE_API_KEY"])
    XCTAssertEqual(model.sttLanes.map(\.title), ["File transcription", "Live transcript"])
    XCTAssertFalse(
      model.serviceKeyAccounts.contains { $0.hasPrefix("STT_") },
      "STT keys ride on the lanes, never on Service keys")

    try model.setSttLaneEndpoint("file", " https://asr.example/v1/audio/transcriptions ")
    XCTAssertEqual(writes.last?.key, "STT_FILE_ENDPOINT")
    XCTAssertEqual(writes.last?.value, "https://asr.example/v1/audio/transcriptions")
    try model.setSttLaneEndpoint("live", "wss://asr.example/v1/audio/transcribe")
    XCTAssertEqual(writes.last?.key, "STT_LIVE_ENDPOINT")
    XCTAssertEqual(writes.map(\.key), ["STT_FILE_ENDPOINT", "STT_LIVE_ENDPOINT"])

    try model.setSttLaneEndpoint("ndjson", "https://x")
    XCTAssertEqual(writes.count, 2, "an unknown lane id writes nothing (two lanes, not three)")
    XCTAssertNil(model.lastError)
  }

  /// The bridge titles lanes in English for the CLI; the panel names them by id
  /// so the Polish catalog can carry them, and a rejected endpoint reads as one
  /// sentence under the field instead of the bridge's reason.
  func testSttLaneCardsAreTitledByIdAndExplainARejectedScheme() async {
    let model = await makeModel()
    XCTAssertEqual(
      model.sttLanes.map(SttLaneCard.title(for:)), ["File transcription", "Live transcription"])
    let unknown = CsSttLane(
      id: "ndjson", title: "NDJSON stream", accepts: "", placeholder: "", endpoint: nil,
      endpointWireKey: "STT_NDJSON_ENDPOINT", keyAccount: "STT_NDJSON_API_KEY", apiKeySet: false,
      keyRequired: false)
    XCTAssertEqual(
      SttLaneCard.title(for: unknown), "NDJSON stream", "an unknown lane keeps its own title")

    XCTAssertEqual(
      SttLaneCard.saveMessage(for: CsError.Config(msg: "endpoint requires http(s)")),
      "This address needs http:// or https://.")
    XCTAssertEqual(
      SttLaneCard.saveMessage(for: CsError.Config(msg: "endpoint requires ws(s)")),
      "This address needs ws:// or wss://.")
    XCTAssertEqual(
      SttLaneCard.saveMessage(
        for: CsError.Config(msg: "plaintext endpoints are allowed only on loopback")),
      "plaintext endpoints are allowed only on loopback",
      "other reasons are shown as the bridge states them")
  }

  /// The account row shows one action: `Sign out` while connected, `Sign in`
  /// otherwise — and names the connected account when the id token does.
  func testAccountRowDescribesStorageWithoutClaimingServiceAcceptance() {
    var provider = CsProviderOption.sampleProviders[1]
    XCTAssertEqual(provider.id, "openai-responses")
    XCTAssertEqual(AccountLoginRow.status(for: provider), "Not connected")
    provider.accountSignedIn = true
    // The state is the one "Saved" word (W0-03, a11); the signed-in identity
    // is named on its own line under the row name, not inside the state.
    XCTAssertEqual(AccountLoginRow.status(for: provider), "Saved")
    XCTAssertNil(AccountLoginRow.identityLine(for: provider))
    provider.accountIdentity = "user@example.com"
    XCTAssertEqual(AccountLoginRow.status(for: provider), "Saved")
    XCTAssertEqual(
      AccountLoginRow.identityLine(for: provider), "Saved account: user@example.com")
    provider.accountSignedIn = false
    XCTAssertNil(
      AccountLoginRow.identityLine(for: provider), "a signed-out row names no account")
    XCTAssertEqual(AccountLoginRow.brand(for: provider), "ChatGPT")

    let google = CsProviderOption.sampleProviders[4]
    XCTAssertEqual(google.id, "google-gemini")
    XCTAssertTrue(google.accountLoginEnabled)
    XCTAssertEqual(AccountLoginRow.brand(for: google), "Google")
  }

  /// LLMLaneEditor.body reads `llmLane` per menu item; the FFI loader must not.
  func testLlmLaneHitsRuntimeProviderOncePerLanePerRefresh() async {
    var assistiveHits = 0
    var formattingHits = 0
    let store = MockProviderStore()
    let model = SettingsViewModel(
      engine: MockSettingsEngine(providerStore: store), permissionProbe: MockPermissionProbe(),
      runtimeLlmLaneProvider: { lane in
        if lane == .assistive {
          assistiveHits += 1
        } else {
          formattingHits += 1
        }
        return store.runtimeLane(lane)
      }
    )

    for _ in 0..<25 {
      for lane in LLMLane.allCases {
        let projected = model.llmLane(lane)
        _ = projected.providerId
        _ = projected.resolvedModel
        _ = projected.providerDisplayName
      }
    }
    XCTAssertEqual(assistiveHits, 1)
    XCTAssertEqual(formattingHits, 1)

    model.setFormattingLevel("smart")
    for _ in 0..<10 {
      for lane in LLMLane.allCases {
        _ = model.llmLane(lane)
      }
    }
    XCTAssertEqual(assistiveHits, 2)
    XCTAssertEqual(formattingHits, 2)
  }

  /// The wire badge names the protocol, so a card title drops only the
  /// trailing parenthesis that repeats that same wire. A product name in
  /// parentheses stays (round 15, 2026-10-18).
  func testProviderCardTitleDropsOnlyItsOwnWireSuffix() {
    XCTAssertEqual(
      ProviderCard.title(displayName: "OpenAI (Responses)", wire: "Responses"), "OpenAI")
    XCTAssertEqual(
      ProviderCard.title(displayName: "Anthropic (Messages)", wire: "Messages"), "Anthropic")
    XCTAssertEqual(ProviderCard.title(displayName: "xAI (Grok)", wire: "Responses"), "xAI (Grok)")
    XCTAssertEqual(
      ProviderCard.title(displayName: "Libraxis (Messages)", wire: "Responses"),
      "Libraxis (Messages)", "another wire's name is part of the title")
    XCTAssertEqual(
      ProviderCard.title(displayName: " (Responses)", wire: "Responses"), " (Responses)",
      "a title is never cut down to nothing")
  }
}
