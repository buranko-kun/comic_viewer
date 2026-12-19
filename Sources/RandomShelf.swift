import SwiftUI
import CoreGraphics
import Observation
import AppKit

// MARK: - Random "shuffle" shelf

/// Deterministic PRNG so a shuffle seed reproduces the same sample across re-renders (and even after
/// a view's @State resets on navigation) — the random set stays stable for the session.
struct SplitMix64: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

/// A session-scoped "surprise me" shelf state for one catalog engine: whether the random landing is
/// active, and the seed that fixes which random comics show. `sample` picks `count` items in a
/// stable pseudo-random order for the current seed (O(count), no full shuffle of a 70k catalog).
@MainActor @Observable
final class RandomShelf {
    static let online = RandomShelf()

    /// Random landing on by default — the section opens on a random set until you pick a letter.
    var active = true
    private(set) var seed: UInt64 = .random(in: .min ... .max)
    @ObservationIgnored private var startupSeeds: [String: UInt64] = [:]

    /// New random set (and ensure the shuffle view is showing).
    func reshuffle() { seed = .random(in: .min ... .max); active = true }

    func sample<T>(_ items: [T], count: Int = 200) -> [T] {
        guard items.count > count else {
            var rng = SplitMix64(seed: seed); return items.shuffled(using: &rng)
        }
        var rng = SplitMix64(seed: seed)
        let n = UInt64(items.count)
        var picked: [Int] = []; var seen = Set<Int>()
        while picked.count < count {
            let i = Int(rng.next() % n)
            if seen.insert(i).inserted { picked.append(i) }
        }
        return picked.map { items[$0] }
    }

    /// The startup shelf is already random and grows by appending. Keep its first screen fixed
    /// across 18 → 200 → full-catalog publication, but honor an explicit reshuffle immediately.
    func sampleCatalog(_ items: [RemoteComic], startup: [RemoteComic]?, scope: String) -> [RemoteComic] {
        if let startup, !startup.isEmpty {
            if startupSeeds[scope] == nil { startupSeeds[scope] = seed }
            if startupSeeds[scope] == seed { return startup }
        }
        return sample(items)
    }
}
