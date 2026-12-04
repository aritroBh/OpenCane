//
//  VLMClient.swift
//  CaneKit
//
//  Pluggable vision-language providers for "Where am I", the hazard watch, "Ask OpenCane" and the
//  conversational assistant. Request bodies and response parsing live in CaneKitLogic
//  (VLMRequest / VLMResponse, unit-tested); this file is only transport, key plumbing and the
//  cloud → on-device fallback. Provider order when `VLM_PROVIDER` is empty: custom (Muse) →
//  Anthropic → Gemini → OpenAI, whichever has a key.
//
//  Why a fallback chain: "Where am I" must never need a key or a network (AGENTS.md), so the
//  app always holds a client that ends in `OnDeviceVLMClient`.
//
//  Owner: `AppModel.init` resolves ONE client (`VLMClientFactory.resolved(context:)`) and hands
//  it to `SceneDescriber`, `HazardScanner` and `ConversationCoordinator`.
//  Tests: `VLMCodecTests` (request / response shapes, `openAIRequestOmitsReasoningEffortUnlessAsked`);
//  the transport and fallback here are not unit-tested — `testWhereAmIWithoutKeyReportsGracefully`
//  and `testWhereAmIDescribesAStreetViewFrame` cover the no-key path end to end.
//
//  Threading / isolation: everything here is `nonisolated` and Sendable (immutable structs,
//  a shared `URLSession`), so a client can be held by the main-actor `SceneDescriber` and
//  awaited from it. With NonisolatedNonsendingByDefault (ios/project.yml) `describe(jpeg:)` runs
//  on the caller's executor — main, for SceneDescriber: URL/body building and base64 happen
//  there, the URLSession await suspends, and parsing resumes there. None of it blocks main for
//  long; the heavy JPEG encode happens earlier, off main.
//
//  Keys (hard rule 4): read from Secrets.plist only, sent only as request headers to the
//  provider's own host, never logged. Error text surfaced to the UI comes from CaneKitLogic's
//  `VLMResponse.checkStatus` / `VLMError`, not from request headers.
//

import CaneKitLogic
import Foundation
import Synchronization

/// Which kind of model wrote a scene sentence. `SceneDescriber` must know, because a cloud
/// sentence has to pass `CloudSceneGate` while an on-device sentence was already vetted by
/// `SceneVocabulary.isFaithful` and is two sentences by design ("1.4 meters ahead, obstacle.
/// Ahead: a crosswalk …"), which the gate's one-sentence cap would chop in half.
nonisolated enum VLMAnswerSource: Sendable {
    /// A cloud provider (Gemini / Anthropic / OpenAI / custom) wrote it: gate it.
    case cloud
    /// `OnDeviceVLMClient` wrote it: speak it as it is.
    case onDevice
}

/// One scene sentence and who wrote it.
///
/// The three defaulted fields (Step 47) are provenance for the Details tab's "Scene engine" card:
/// a walker (or the owner) can read *which* model answered, how long the cloud took and why it was
/// skipped. They default so every existing `VLMAnswer(text:source:)` call still compiles.
nonisolated struct VLMAnswer: Sendable {
    /// The sentence as the model (or template) produced it, before any gate.
    let text: String
    /// Who produced it; decides whether `SceneDescriber` runs `CloudSceneGate`.
    let source: VLMAnswerSource
    /// Display name of the client that actually wrote `text` ("Muse", "Gemini", "On-device").
    /// "" only if a client forgot to fill it; the default `describeScene` always does.
    var answeredBy: String = ""
    /// Wall-clock ms the cloud call took when the cloud was tried — until it answered, or until it
    /// failed and the on-device client took over. nil when no cloud was tried (on-device only).
    var cloudMs: Int? = nil
    /// Why the cloud did not answer (`localizedDescription` of the primary's error: "The request
    /// timed out.", "HTTP 429: …"), set only by `FallbackVLMClient` when it fell back. nil when the
    /// cloud answered or was never tried.
    var fallbackReason: String? = nil
}

/// Who answered the last hazard-watch request through a `FallbackVLMClient`, and why. The hazard
/// path returns a bare `String` (`describe(jpeg:prompt:)`), so this record is the side channel that
/// carries its provenance to `HazardScanner.lastWatchSource` / `lastWatchReason` for the Scene
/// engine card. Plain value; read and written under `VLMHazardOutcomeBox`'s lock.
nonisolated struct VLMHazardOutcome: Sendable, Equatable {
    /// Display name of the client whose reply was used ("Muse" / "On-device").
    let answeredBy: String
    /// ms the cloud took to answer, or to fail / hit `hazardDeadline` before the fallback ran.
    let cloudMs: Int
    /// The cloud's error when it did not answer ("The request timed out." after `hazardDeadline`);
    /// nil when the cloud answered.
    let fallbackReason: String?
}

/// A lock-guarded slot for the last `VLMHazardOutcome`. A class, not a struct field, because
/// `FallbackVLMClient` is an immutable `Sendable` struct shared by `SceneDescriber`,
/// `HazardScanner` and `ConversationCoordinator`: the one instance the factory builds must be the
/// one the scanner reads. `Mutex` (Synchronization) keeps it `Sendable` without `@unchecked`.
nonisolated final class VLMHazardOutcomeBox: Sendable {
    /// The slot; nil until the first hazard-watch request completes.
    private let slot = Mutex<VLMHazardOutcome?>(nil)
    /// The last outcome, or nil before the first request.
    var last: VLMHazardOutcome? { slot.withLock { $0 } }
    /// Records `outcome` (called by `FallbackVLMClient.describe` on the hazard path).
    func record(_ outcome: VLMHazardOutcome) { slot.withLock { $0 = outcome } }
}

/// A vision-language provider that turns one JPEG into one short spoken sentence.
nonisolated protocol VLMClient: Sendable {
    /// Display name for the UI ("Muse", "Anthropic", "Gemini", "OpenAI", "On-device").
    var name: String { get }
    /// True only for `OnDeviceVLMClient`: its answers are already gated and must not be re-gated.
    var isOnDevice: Bool { get }
    /// The on-device client this one falls back to, or nil when there is none (only
    /// `FallbackVLMClient` has one). `SceneDescriber` speaks it when the gate refuses the cloud
    /// sentence, so a refusal still answers the walker.
    var onDeviceFallback: (any VLMClient)? { get }
    /// Provenance of the last hazard-watch reply, or nil for a client that has no cloud → on-device
    /// choice to report (only `FallbackVLMClient` records one). `HazardScanner.runWatch` reads it
    /// right after `describe(jpeg:prompt: HazardPrompt.text)` returns.
    var lastHazardOutcome: VLMHazardOutcome? { get }
    /// How long the cloud gets for a hazard prompt before the on-device client answers instead
    /// (`FallbackVLMClient.hazardDeadline`), or nil when there is no cloud to wait for. Shown on the
    /// Scene engine card ("on-device after 2.5 s").
    var hazardCloudDeadline: Duration? { get }
    /// The cloud client inside this one, or nil when there is none.
    ///
    /// Used by "Ask OpenCane" (`SceneDescriber.run`) and by `ConversationCoordinator` (a free-form
    /// query with no cloud client gets one honest "I need a network model" line). It exists
    /// because those paths must NOT fall back silently.
    /// `describe(jpeg:prompt:)` on a `FallbackVLMClient` answers a failed cloud call with the
    /// on-device client, which ignores the prompt entirely and returns a scene description — for
    /// "Where am I" that is exactly right, but as the answer to "is there a bench on my left?" it
    /// is a different question's answer spoken as if it were this one's. Asking the cloud client
    /// directly makes a failure a failure, which the walker is then told about.
    ///
    /// ⚠ **Contract for a new client: if it ignores `prompt`, it must return nil here.** The
    /// default below returns `self` for anything that is not `isOnDevice`, which is correct for
    /// every client that exists (`OpenAICompatibleClient`, `AnthropicClient`, `GeminiClient` all
    /// pass `prompt` through, and `OnDeviceVLMClient` is excluded by `isOnDevice`) — but it fails
    /// *open*, so a future wrapper that quietly drops the prompt would answer "is there a bench?"
    /// with a generic description spoken as the answer. That is the one failure this property
    /// exists to prevent (review round 1 raised it; the default is kept because inverting it would
    /// silently break the question path the moment a provider forgot to opt in, which is the worse
    /// direction to fail in).
    var cloudPrimary: (any VLMClient)? { get }
    /// One image + a prompt → text. `prompt` is `ScenePrompt.text` for "Where am I",
    /// `HazardPrompt.text` for the hazard watch, `QuestionPrompt.text(for:)` for "Ask OpenCane" and
    /// a `ConversationPrompt.buildUserPrompt` string for the assistant. Throws `VLMError` (HTTP
    /// status, malformed body) or `URLError` (transport, 18 s request / 25 s total timeout; 2.5 s
    /// `timedOut` for a hazard prompt inside `FallbackVLMClient`).
    func describe(jpeg: Data, prompt: String) async throws -> String
    /// "Where am I", with the provenance the gate needs. Caller: `SceneDescriber.describe()`.
    func describeScene(jpeg: Data) async throws -> VLMAnswer
}

nonisolated extension VLMClient {
    /// Cloud providers are the default: only `OnDeviceVLMClient` overrides this.
    var isOnDevice: Bool { false }
    /// Only `FallbackVLMClient` has a fallback.
    var onDeviceFallback: (any VLMClient)? { nil }
    /// A bare client is its own cloud client, unless it is the on-device one (which has none).
    var cloudPrimary: (any VLMClient)? { isOnDevice ? nil : self }
    /// A bare client makes no cloud → on-device choice, so it has nothing to report.
    var lastHazardOutcome: VLMHazardOutcome? { nil }
    /// Only `FallbackVLMClient` races the cloud against a deadline.
    var hazardCloudDeadline: Duration? { nil }

    /// "Where am I": the scene prompt. Callers: the default `describeScene(jpeg:)` below and
    /// `SceneDescriber.grounded` / `groundedAnswer` (re-asking the on-device fallback after the
    /// gate refused a cloud sentence).
    func describe(jpeg: Data) async throws -> String {
        try await describe(jpeg: jpeg, prompt: ScenePrompt.text)
    }

    /// Default: this client answered for itself, so the source is its own kind and `answeredBy` is
    /// its own name; a bare cloud client also reports its round trip as `cloudMs`.
    func describeScene(jpeg: Data) async throws -> VLMAnswer {
        let started = Date()
        let text = try await describe(jpeg: jpeg)
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        return VLMAnswer(text: text, source: isOnDevice ? .onDevice : .cloud, answeredBy: name,
                         cloudMs: isOnDevice ? nil : ms)
    }
}

/// Cloud first, on-device when the cloud fails (no network, bad key, quota, timeout) — so
/// "Where am I" and the hazard watch always answer something.
/// Built only by `VLMClientFactory.resolved` (cloud primary + `OnDeviceVLMClient` fallback).
nonisolated struct FallbackVLMClient: VLMClient {
    /// The cloud provider tried first.
    let primary: any VLMClient
    /// The on-device client that answers when the cloud throws (anything but cancellation) or,
    /// for the hazard watch, misses `hazardDeadline`.
    let fallback: any VLMClient
    /// "Muse + On-device" etc.: shown on the Hazards card and logged as `provider`.
    var name: String { "\(primary.name) + \(fallback.name)" }
    /// What `SceneDescriber` speaks when `CloudSceneGate` refuses the cloud sentence.
    var onDeviceFallback: (any VLMClient)? { fallback }
    /// The cloud half, which "Ask OpenCane" asks directly so a cloud failure is reported rather
    /// than answered by the on-device describer (see the protocol's doc comment).
    var cloudPrimary: (any VLMClient)? { primary.cloudPrimary }

    /// The hazard watch cannot wait for the cloud's full 18–25 s timeout: a reply that late is about
    /// a place the walker has left. For `HazardPrompt.text` the cloud gets this long, then the
    /// on-device client answers instead (review round 5).
    var hazardDeadline: Duration = .seconds(2.5)
    /// Who answered the last hazard-watch request and why (Step 47). A `let` with a default, so
    /// it stays out of the memberwise `init(primary:fallback:)` and every copy of this struct
    /// shares the one box the factory created.
    let hazardOutcomes = VLMHazardOutcomeBox()
    /// `hazardOutcomes.last`, for `HazardScanner`.
    var lastHazardOutcome: VLMHazardOutcome? { hazardOutcomes.last }
    /// `hazardDeadline`, for the Scene engine card.
    var hazardCloudDeadline: Duration? { hazardDeadline }

    /// Hazard prompt: the cloud races `hazardDeadline`; any failure or timeout falls back to
    /// on-device unless this task itself was cancelled (then `CancellationError`), and the outcome
    /// (who answered, cloud ms, the cloud's error) is recorded in `hazardOutcomes`. Any other
    /// prompt: the cloud with its full timeouts; `CancellationError` is rethrown (a cancelled
    /// request must not trigger the fallback), every other error falls back with the same prompt —
    /// which the on-device client ignores, so callers that need *their* prompt answered use
    /// `cloudPrimary` instead.
    func describe(jpeg: Data, prompt: String) async throws -> String {
        if prompt == HazardPrompt.text {
            let primary = self.primary
            let started = Date()
            let reason: String
            do {
                let reply = try await Self.first(within: hazardDeadline) {
                    try await primary.describe(jpeg: jpeg, prompt: prompt)
                }
                hazardOutcomes.record(VLMHazardOutcome(answeredBy: primary.name,
                                                       cloudMs: Self.ms(since: started),
                                                       fallbackReason: nil))
                return reply
            } catch {
                if Task.isCancelled { throw CancellationError() }
                reason = error.localizedDescription
            }
            let cloudMs = Self.ms(since: started)
            let reply = try await fallback.describe(jpeg: jpeg, prompt: prompt)
            hazardOutcomes.record(VLMHazardOutcome(answeredBy: fallback.name, cloudMs: cloudMs,
                                                   fallbackReason: reason))
            return reply
        }
        do { return try await primary.describe(jpeg: jpeg, prompt: prompt) }
        catch is CancellationError { throw CancellationError() }
        catch {
            // Step 70: a cancelled URLSession request throws URLError(.cancelled), not
            // CancellationError — do not burn the on-device model on a describe nobody wants.
            if Task.isCancelled { throw CancellationError() }
            return try await fallback.describe(jpeg: jpeg, prompt: prompt)
        }
    }

    /// Same fallback order as `describe`, but the answer carries who wrote it: when the cloud
    /// failed (no network, bad key, quota) the on-device sentence comes back marked `.onDevice`,
    /// so `SceneDescriber` speaks it whole instead of running it through the cloud gate — and
    /// carries `fallbackReason` (the cloud's error text) and `cloudMs` (how long the cloud was
    /// given before it failed), so the Scene engine card can say why Muse did not answer.
    func describeScene(jpeg: Data) async throws -> VLMAnswer {
        let started = Date()
        do { return try await primary.describeScene(jpeg: jpeg) }
        catch is CancellationError { throw CancellationError() }
        catch {
            if Task.isCancelled { throw CancellationError() }   // Step 70: see `describe`
            let cloudMs = Self.ms(since: started)
            var answer = try await fallback.describeScene(jpeg: jpeg)
            answer.cloudMs = cloudMs
            answer.fallbackReason = error.localizedDescription
            return answer
        }
    }

    /// Whole milliseconds since `started`.
    private static func ms(since started: Date) -> Int {
        Int(Date().timeIntervalSince(started) * 1000)
    }

    /// Runs `op`, but gives up after `limit` (throws `URLError(.timedOut)` and cancels `op`).
    /// A task-group race: whichever child finishes first wins and `defer { cancelAll() }` cancels
    /// the other; an error from `op` before the deadline is rethrown as is.
    /// - Parameters:
    ///   - limit: the deadline (`hazardDeadline`, 2.5 s).
    ///   - op: the cloud call.
    /// - Returns: `op`'s reply when it beat the deadline.
    static func first(within limit: Duration,
                      _ op: @escaping @Sendable () async throws -> String) async throws -> String {
        try await withThrowingTaskGroup(of: String?.self) { group in
            group.addTask { try await op() }
            group.addTask { try await Task.sleep(for: limit); return nil }
            defer { group.cancelAll() }
            guard let first = try await group.next(), let reply = first else { throw URLError(.timedOut) }
            return reply
        }
    }
}

/// Picks and builds the provider from Secrets.plist. Namespace only.
nonisolated enum VLMClientFactory {

    /// What the app actually uses: `VLM_PROVIDER = ondevice` → on-device only; a cloud key →
    /// cloud with on-device fallback; no key → on-device. Never nil, never needs the network.
    static func resolved(context: SceneContext) -> any VLMClient {
        let onDevice = OnDeviceVLMClient(context: context)
        if Secrets.string("VLM_PROVIDER")?.lowercased() == "ondevice" { return onDevice }
        guard let cloud = fromSecrets() else { return onDevice }
        return FallbackVLMClient(primary: cloud, fallback: onDevice)
    }

    /// The configured provider, or nil when no key is present.
    /// `VLM_PROVIDER` (custom / anthropic / gemini / openai) pins one; if that provider lacks a
    /// key, the others are tried in `VLMProvider.allCases` order. Empty or unknown
    /// `VLM_PROVIDER` uses custom → anthropic → gemini → openai. Called once by
    /// `resolved(context:)`.
    static func fromSecrets() -> (any VLMClient)? {
        // Case-insensitive: "Gemini" in Secrets.plist must not silently fall back (Antigravity review).
        let requested = Secrets.string("VLM_PROVIDER").flatMap { VLMProvider(rawValue: $0.lowercased()) }
        let order: [VLMProvider] = requested.map { [$0] } ?? [.custom, .anthropic, .gemini, .openai]
        for provider in order {
            if let client = make(provider) { return client }
        }
        // A requested provider without a key: try the others rather than fail silently.
        if requested != nil {
            for provider in VLMProvider.allCases where provider != requested {
                if let client = make(provider) { return client }
            }
        }
        return nil
    }

    /// Build `provider` if its key (and, for custom, base URL) is set; nil otherwise. Model
    /// defaults when the `*_MODEL` key is empty: custom "muse-1.3", OpenAI "gpt-4o-mini",
    /// Anthropic "claude-opus-5", Gemini "gemini-2.5-flash".
    private static func make(_ provider: VLMProvider) -> (any VLMClient)? {
        switch provider {
        case .custom:
            guard let base = Secrets.string("CUSTOM_BASE_URL"), let key = Secrets.string("CUSTOM_API_KEY") else { return nil }
            // Muse Spark reasons before it answers, and `max_tokens` covers the thinking as well as
            // the sentence. Left at the model's own default the phone measured 11 s and an empty
            // reply. "low" is the documented floor ("none" is a 400) and the right depth for
            // naming what a camera sees. `CUSTOM_REASONING_EFFORT` can name a different level, but
            // ⚠ it cannot opt out: `Secrets.string` treats "" as missing, so an empty value still
            // sends "low". An endpoint that rejects the field has no switch today.
            return OpenAICompatibleClient(name: "Muse", baseURL: base, apiKey: key,
                                          model: Secrets.string("CUSTOM_MODEL") ?? "muse-1.3",
                                          reasoningEffort: Secrets.string("CUSTOM_REASONING_EFFORT")
                                              ?? VLMRequest.lowReasoningEffort)
        case .openai:
            guard let key = Secrets.string("OPENAI_API_KEY") else { return nil }
            return OpenAICompatibleClient(name: "OpenAI", baseURL: "https://api.openai.com/v1", apiKey: key,
                                          model: Secrets.string("OPENAI_MODEL") ?? "gpt-4o-mini")
        case .anthropic:
            guard let key = Secrets.string("ANTHROPIC_API_KEY") else { return nil }
            return AnthropicClient(apiKey: key, model: Secrets.string("ANTHROPIC_MODEL") ?? "claude-opus-5")
        case .gemini:
            guard let key = Secrets.string("GEMINI_API_KEY") else { return nil }
            return GeminiClient(apiKey: key, model: Secrets.string("GEMINI_MODEL") ?? "gemini-2.5-flash")
        }
    }
}

// MARK: - Shared transport

/// One session for all providers: no waiting for connectivity, 18 s idle / 25 s total per request,
/// so a dead network falls through to the on-device client rather than hanging, while a model that
/// is merely slow is allowed to finish. The hazard watch cuts the cloud off far sooner
/// (`FallbackVLMClient.hazardDeadline`, 2.5 s) because nobody is waiting for that one.
///
/// ⚠ Measured on the phone, which is why these are not 8 and 12 any more: a "Where am I" through
/// Muse Spark took **10,748 ms** end to end and the 8 s request timeout cancelled it every single
/// time, so the walker always heard the on-device template and the cloud model may as well not
/// have been configured. Muse Spark is a *reasoning* model — it thinks before it answers, and a
/// JPEG has to be uploaded first — so ten seconds is its normal cost, not a fault.
///
/// The budget is only spendable by "Where am I", which the walker asked for and waits for standing
/// still; every safety path has its own much shorter deadline and none of them waits on this.
/// A dead network still fails in seconds, because `waitsForConnectivity = false` means an
/// unreachable host errors immediately rather than burning the budget.
/// A lazily initialised global `let` — thread-safe one-time init.
nonisolated private let vlmSession: URLSession = {
    let c = URLSessionConfiguration.default
    // Fail fast on a dead network: the on-device fallback answers instead of a long silence.
    c.waitsForConnectivity = false
    c.timeoutIntervalForRequest = 18
    c.timeoutIntervalForResource = 25
    return URLSession(configuration: c)
}()

/// JSON POST shared by every provider: sets Content-Type, adds `headers` (auth), sends `body`
/// on `vlmSession`, and returns the response body after `VLMResponse.checkStatus` (CaneKitLogic)
/// has turned any non-2xx status into a `VLMError`.
nonisolated private func post(_ url: URL, headers: [String: String], body: Data) async throws -> Data {
    var request = URLRequest(url: url)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    for (k, v) in headers { request.setValue(v, forHTTPHeaderField: k) }
    request.httpBody = body
    let (data, response) = try await vlmSession.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw VLMError.malformed("no HTTP response") }
    try VLMResponse.checkStatus(http.statusCode, data: data)
    return data
}

// MARK: - Providers

/// OpenAI's chat/completions and anything that speaks the same dialect (Muse 1.3 for this build).
nonisolated struct OpenAICompatibleClient: VLMClient {
    /// "Muse" (custom endpoint) or "OpenAI".
    let name: String
    /// API root, e.g. "https://api.openai.com/v1"; normalised in `describe` (see below).
    let baseURL: String
    /// Sent as `Authorization: Bearer <key>`.
    let apiKey: String
    /// `model` field of the chat request.
    let model: String
    /// Value for the request's top-level `reasoning_effort`, or nil to omit the field.
    ///
    /// nil for plain OpenAI — a non-reasoning chat model rejects the field outright. "low" for the
    /// `custom` provider, which is Muse Spark: a reasoning model that, left to choose for itself,
    /// thinks for longer than a walking pace allows and can spend the entire token budget doing it.
    /// Overridable from `Secrets.plist` (`CUSTOM_REASONING_EFFORT`) to another non-empty level
    /// without a rebuild. ⚠ Not to nil: an empty plist value counts as missing and the factory
    /// then passes "low" (see `VLMClientFactory.make`). Pinned by
    /// `openAIRequestOmitsReasoningEffortUnlessAsked` (nil → field absent).
    var reasoningEffort: String? = nil

    /// POST `<base>/chat/completions` with the image as a base64 data-URL message part and
    /// `prompt` as the text part. Throws `VLMError.malformed("bad base URL")` for a base with no
    /// scheme.
    func describe(jpeg: Data, prompt: String) async throws -> String {
        // Accept "https://host/v1", "https://host/v1/", or a full ".../chat/completions".
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        if !base.hasSuffix("/chat/completions") { base += "/chat/completions" }
        guard let url = URL(string: base), url.scheme != nil else { throw VLMError.malformed("bad base URL") }
        let body = try VLMRequest.openAICompatible(model: model, jpegBase64: jpeg.base64EncodedString(),
                                                   prompt: prompt, reasoningEffort: reasoningEffort)
        let data = try await post(url, headers: ["Authorization": "Bearer \(apiKey)"], body: body)
        return try VLMResponse.openAICompatible(data)
    }
}

/// Anthropic Messages API (`/v1/messages`, `anthropic-version: 2023-06-01`).
nonisolated struct AnthropicClient: VLMClient {
    /// Display / log name.
    let name = "Anthropic"
    /// Sent as `x-api-key`.
    let apiKey: String
    /// Claude model ID (default "claude-opus-5" from `VLMClientFactory.make`).
    let model: String

    /// POST the image as a base64 `image` content block plus `prompt` as a text block. The URL is
    /// a constant literal, the file's one force unwrap.
    func describe(jpeg: Data, prompt: String) async throws -> String {
        let url = URL(string: "https://api.anthropic.com/v1/messages")!      // constant: cannot fail
        let body = try VLMRequest.anthropic(model: model, jpegBase64: jpeg.base64EncodedString(), prompt: prompt)
        let data = try await post(url, headers: ["x-api-key": apiKey, "anthropic-version": "2023-06-01"], body: body)
        return try VLMResponse.anthropic(data)
    }
}

/// Google Gemini `generateContent` (v1beta).
nonisolated struct GeminiClient: VLMClient {
    /// Display / log name.
    let name = "Gemini"
    /// Sent as `x-goog-api-key` (header, not a URL query parameter, so it never lands in logs).
    let apiKey: String
    /// Gemini model ID; part of the URL path.
    let model: String

    /// POST the image as inline base64 data plus `prompt`. The model goes in the URL, so
    /// `VLMRequest.gemini` takes no model argument.
    func describe(jpeg: Data, prompt: String) async throws -> String {
        // The model name comes from Secrets.plist: encode it and never force-unwrap.
        let m = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? model
        guard let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(m):generateContent") else {
            throw VLMError.malformed("bad Gemini model name")
        }
        let body = try VLMRequest.gemini(jpegBase64: jpeg.base64EncodedString(), prompt: prompt)
        let data = try await post(url, headers: ["x-goog-api-key": apiKey], body: body)
        return try VLMResponse.gemini(data)
    }
}
