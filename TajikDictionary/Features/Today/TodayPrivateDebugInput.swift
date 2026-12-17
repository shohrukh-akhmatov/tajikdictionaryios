#if DEBUG
import CryptoKit
import Foundation

/// DEV-04 private compilation only. The owner prepares and signs the bundle
/// using the private review packet; this loader never stages or downloads data.
/// Set both run-scheme environment variables locally, not in a shared scheme.
/// The private resource is intentionally absent from default app builds.
@MainActor
enum TodayPrivateDebugInput {
    private static let expected = TodayCandidate.References(
        lessonID: "zt07.en.a2.request.v1", storyID: "a2_08", grammarItemID: "A1-U07-T03-P2-03"
    )
    private static let candidateDigest = "b51feffc2911eb4e9e7eb2d67995bc6f352e380f975687321c04a5f6dc18e476"
    private static let readerDigest = "f17f158939347b0eba7a1e9d1b72f2d79890a5e5d41a1cb2e53bfd505884364d"

    private struct ReaderEnvelope: Decodable {
        let stories: [GradedStory]
    }

    static func load(profileID: String, isChild: Bool) -> TodayPreviewCandidateInput? {
        let environment = ProcessInfo.processInfo.environment
        guard !isChild, !profileID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              environment["ZABONO_DEV04_PRIVATE_TODAY"] == "YES",
              let approvedProfile = environment["ZABONO_DEV04_PROFILE_ID"],
              approvedProfile.utf8.elementsEqual(profileID.utf8) else { return nil }
        return approvedInput
    }

    private static let approvedInput: TodayPreviewCandidateInput? = {
        guard let data = verifiedResource("today_a2.v1", maxBytes: 32_768, digest: candidateDigest),
              let readers = verifiedResource("graded_readers", maxBytes: 8_388_608, digest: readerDigest),
              let catalog = try? JSONDecoder().decode(ReaderEnvelope.self, from: readers) else { return nil }
        let input = TodayPreviewCandidateInput(data: data, expected: expected, vettedStories: catalog.stories)
        // Applies inactive/text-only/no-audio flags, exact references and unique
        // A2 story/question validation, plus bounds for nonempty opening prompts.
        return input.prompts != nil ? input : nil
    }()

    private static func verifiedResource(_ name: String, maxBytes: Int, digest: String) -> Data? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "json"),
              let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let size = values.fileSize, (1...maxBytes).contains(size),
              let data = try? Data(contentsOf: url), data.count == size else { return nil }
        let actual = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return actual == digest ? data : nil
    }
}
#endif
