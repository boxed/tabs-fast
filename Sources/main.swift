import Cocoa
import SQLite3

struct SongsterrSong: Decodable {
    let songId: Int
    let artist: String
    let title: String
    let hasChords: Bool?
}

// The chord sheet as embedded in the Songsterr chords page's state JSON.
struct ChordNote: Decodable {
    let index: Int
    let name: String
}

struct ChordType: Decodable {
    let suffix: String
}

struct Chord: Decodable {
    let baseNote: ChordNote
    let firstNote: ChordNote
    let chordType: ChordType

    var name: String {
        let n = baseNote.name + chordType.suffix
        return baseNote.index == firstNote.index ? n : "\(n)/\(firstNote.name)"
    }
}

struct ChordproPart: Decodable {
    let type: String
    let chord: Chord?
}

struct ChordproItem: Decodable {
    let type: String
    let text: String?
    let line: [ChordproPart]?
}

struct ChordsState: Decodable {
    struct Chordpro: Decodable { let current: [ChordproItem]? }
    let chordpro: Chordpro
}

struct ChordSheet {
    var capo: String?
    var sections: [(name: String, chords: [String])] = []

    var allChords: [String] { dedupe(sections.flatMap { $0.chords }) }
}

func dedupe(_ chords: [String]) -> [String] {
    var out: [String] = []
    for c in chords where out.last != c { out.append(c) }
    return out
}

func parseChordSheet(html: String) -> ChordSheet? {
    guard let open = html.range(of: #"<script id="state"[^>]*>"#, options: .regularExpression),
          let close = html.range(of: "</script>", range: open.upperBound..<html.endIndex),
          let state = try? JSONDecoder().decode(ChordsState.self, from: Data(html[open.upperBound..<close.lowerBound].utf8)),
          let items = state.chordpro.current
    else { return nil }
    var sheet = ChordSheet()
    for item in items {
        switch item.type {
        case "capo": sheet.capo = item.text
        case "section": sheet.sections.append((item.text ?? "", []))
        case "line":
            let chords = (item.line ?? []).compactMap { $0.chord?.name }
            if sheet.sections.isEmpty { sheet.sections.append(("", [])) }
            sheet.sections[sheet.sections.count - 1].chords += chords
        default: break
        }
    }
    sheet.sections = sheet.sections.map { ($0.name, dedupe($0.chords)) }.filter { !$0.chords.isEmpty }
    return sheet.sections.isEmpty ? nil : sheet
}

// The 2-4 chord sequence that covers the most of the song, rotated to start the way the song first plays it.
// Chords may repeat within the loop ("C Em G Em"), but it must not just be a shorter loop played twice.
func mainLoop(_ seq: [String]) -> [String]? {
    var best: [String]?
    var bestScore = 0
    for n in 2...4 where seq.count >= n {
        var counts: [[String]: Int] = [:]
        var order: [[String]] = []
        for i in 0...(seq.count - n) {
            let gram = Array(seq[i..<(i + n)])
            let periodic = n == 4 && gram[0] == gram[2] && gram[1] == gram[3]
            guard gram.first != gram.last, !periodic else { continue }
            if counts[gram] == nil { order.append(gram) }
            counts[gram, default: 0] += 1
        }
        for gram in order where counts[gram]! >= 2 && counts[gram]! * n > bestScore {
            best = gram
            bestScore = counts[gram]! * n
        }
    }
    guard let best else { return nil }
    let rotations = (0..<best.count).map { Array(best[$0...] + best[..<$0]) }
    func firstIndex(_ gram: [String]) -> Int {
        (0...(seq.count - gram.count)).first { Array(seq[$0..<($0 + gram.count)]) == gram } ?? Int.max
    }
    return rotations.min { firstIndex($0) < firstIndex($1) }
}

// Chords recognized from the audio, as printed by analyzer/analyze.py.
struct AudioChords: Codable {
    let video: String?
    let segments: [[AudioSegmentValue]]?
    let error: String?

    // The analyzer always names roots the same way (C#, Eb, F#, Ab, Bb); spell them for the song's key instead.
    var usesFlats: Bool {
        let chords = (segments ?? []).compactMap { segment -> (name: String, weight: Double)? in
            guard segment.count == 4, case .number(let start) = segment[0], case .number(let end) = segment[1],
                  case .text(let name) = segment[2] else { return nil }
            return (name, end - start)
        }
        guard let key = estimateMajorKey(chords) else { return true }
        guard key == 6 else { return keyUsesFlats(key) }
        var rootWeights = [Double](repeating: 0, count: 12)
        for (name, weight) in chords { if let (root, _) = parseRoot(Substring(name)) { rootWeights[root] += weight } }
        return tonicUsesFlats(rootWeights.indices.max { rootWeights[$0] < rootWeights[$1] }!)
    }

    var spelledSequence: [String] {
        let flats = usesFlats
        return simpleSequence.map { respell($0, flats: flats) }
    }

    // Root plus major/minor of each chord held long enough to count, with repeats merged.
    var simpleSequence: [String] {
        var seq: [String] = []
        for segment in segments ?? [] {
            guard segment.count == 4, case .number(let start) = segment[0], case .number(let end) = segment[1],
                  case .text(let simple) = segment[3], end - start >= 0.6 else { continue }
            if seq.last != simple { seq.append(simple) }
        }
        return seq
    }
}

enum AudioSegmentValue: Codable {
    case number(Double)
    case text(String)

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let n = try? container.decode(Double.self) { self = .number(n) } else { self = .text(try container.decode(String.self)) }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .number(let n): try container.encode(n)
        case .text(let t): try container.encode(t)
        }
    }
}

// Song metadata and one track's notes from Songsterr; only the fields needed for scale detection.
struct SongMeta: Decodable {
    struct Track: Decodable {
        let instrumentId: Int?
        let name: String?
    }
    let songId: Int
    let revisionId: Int
    let image: String
    let popularTrackGuitar: Int?
    let tracks: [Track]

    // Riffs live in the rhythm guitar part, so prefer it over the most viewed guitar part, which is often the lead.
    var riffTrack: Int? {
        let guitars = tracks.indices.filter { (24...31).contains(tracks[$0].instrumentId ?? -1) }
        return guitars.first { tracks[$0].name?.lowercased().contains("rhythm") == true } ?? popularTrackGuitar ?? guitars.first
    }
}

struct TabPart: Decodable {
    struct Note: Decodable {
        let fret: Int?
        let string: Int?
        let rest: Bool?
        let dead: Bool?
    }
    struct Beat: Decodable {
        let duration: [Int]?
        let notes: [Note]?
    }
    struct Voice: Decodable { let beats: [Beat]? }
    struct Marker: Decodable { let text: String }
    struct Measure: Decodable {
        let marker: Marker?
        let voices: [Voice]?
    }
    let name: String
    let tuning: [Int]
    let measures: [Measure]
}

// Chord and scale names use ASCII "#" and "b" internally; show the real accidentals. A "b" is a flat only after a
// note letter ("Bb", "Eb/G") or before a number ("m7b5"), so words like "blues" are left alone.
func accidentals(_ s: String) -> String {
    s.replacingOccurrences(of: "#", with: "♯")
        .replacingOccurrences(of: #"(?<=[A-G])b|b(?=\d)"#, with: "♭", options: .regularExpression)
}

let sharpNames = ["C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B"]
let flatNames = ["C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B"]

// Whether the major key with this tonic (or its relative minor) is written with flats: F, Bb, Eb, Ab, Db, Gb.
func keyUsesFlats(_ majorKey: Int) -> Bool { [5, 10, 3, 8, 1, 6].contains((majorKey % 12 + 12) % 12) }

// The usual name of each pitch class on its own. Decides between F# major and Gb major, which both have six
// accidentals: a song or scale centered on Eb is written with flats, one centered on C# or F# with sharps.
let commonNames = ["C", "C#", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B"]

func tonicUsesFlats(_ tonic: Int) -> Bool { commonNames[(tonic % 12 + 12) % 12].hasSuffix("b") }

func noteName(_ pitchClass: Int, flats: Bool) -> String {
    (flats ? flatNames : sharpNames)[(pitchClass % 12 + 12) % 12]
}

// "F#m7" -> (6, "m7")
func parseRoot(_ chord: Substring) -> (pitchClass: Int, rest: Substring)? {
    guard let letter = chord.first, let base = ["C": 0, "D": 2, "E": 4, "F": 5, "G": 7, "A": 9, "B": 11][letter] else { return nil }
    var rest = chord.dropFirst()
    var pc = base
    if rest.first == "#" { pc += 1; rest = rest.dropFirst() } else if rest.first == "b" { pc -= 1; rest = rest.dropFirst() }
    return ((pc + 12) % 12, rest)
}

// Rename the root (and slash bass) of a chord with the spelling of the given key signature.
func respell(_ chord: String, flats: Bool) -> String {
    chord.split(separator: "/", omittingEmptySubsequences: false).map { part in
        guard let (pc, rest) = parseRoot(part) else { return String(part) }
        return noteName(pc, flats: flats) + rest
    }.joined(separator: "/")
}

func isMinorQuality(_ quality: Substring) -> Bool {
    quality.hasPrefix("m") && !quality.hasPrefix("maj") || quality.hasPrefix("dim")
}

// Duration-weighted pitch classes of the chord tones (root, third, fifth).
func chordToneWeights(_ chords: [(name: String, weight: Double)]) -> [Double] {
    var w = [Double](repeating: 0, count: 12)
    for (name, weight) in chords {
        guard let (root, quality) = parseRoot(Substring(name)) else { continue }
        let fifth = quality.hasPrefix("dim") || quality.hasPrefix("m7b5") ? 6 : quality.hasPrefix("aug") ? 8 : 7
        for interval in [0, isMinorQuality(quality) ? 3 : 4, fifth] { w[(root + interval) % 12] += weight }
    }
    return w
}

let majorScale = [0, 2, 4, 5, 7, 9, 11]

// How much of the chord tones the scale on this root covers, from 0 to 1.
func scaleFit(_ weights: [Double], root: Int, intervals: [Int]) -> Double {
    let total = weights.reduce(0, +)
    return total > 0 ? intervals.reduce(0) { $0 + weights[(root + $1) % 12] } / total : 0
}

// How much of the chord tones the major scale on this tonic (or its relative minor) covers, from 0 to 1.
func keyFit(_ weights: [Double], majorKey: Int) -> Double { scaleFit(weights, root: majorKey, intervals: majorScale) }

// Estimate the key from chord tones weighted by duration: the major key (standing for its relative minor too)
// whose scale covers the most, ties going to the one with fewer accidentals.
func estimateMajorKey(_ chords: [(name: String, weight: Double)]) -> Int? {
    let w = chordToneWeights(chords)
    guard w.contains(where: { $0 > 0 }) else { return nil }
    let accidentals = [0, 5, 2, 3, 4, 1, 6, 1, 4, 3, 2, 5]
    return (0..<12).max { a, b in
        let sa = keyFit(w, majorKey: a), sb = keyFit(w, majorKey: b)
        return sa != sb ? sa < sb : accidentals[a] > accidentals[b]
    }
}

// A key: its tonic and its scale, one of the seven-note scales in `scales` ("major", "natural minor", "dorian", ...).
struct MusicKey: Hashable {
    let tonic: Int
    let mode: String

    private var scale: (name: String, intervals: [Int], parent: Int) { scales.first { $0.name == mode }! }
    var majorKey: Int { (tonic + scale.parent) % 12 }
    var root: String { scaleRootName(tonic, scale: mode) }
    var name: String { "\(root) \(mode == "natural minor" ? "minor" : mode)" }
    // The usual shorthand, with real accidentals: upper case for major, lower case for minor ("C", "f♯"); other
    // modes are written out ("G mixolydian").
    var shortName: String {
        let r = accidentals(root)
        switch mode {
        case "major": return r
        case "natural minor": return r.prefix(1).lowercased() + r.dropFirst()
        default: return "\(r) \(mode)"
        }
    }
    // The scale's name in caged's URLs.
    var cagedScale: String {
        ["major": "ionian", "natural minor": "aeolian", "harmonic minor": "harmonic-minor", "phrygian dominant": "phrygian-dominant"][mode] ?? mode
    }

    // How much of the chord tones the key's scale covers, from 0 to 1.
    func fit(_ weights: [Double]) -> Double { scaleFit(weights, root: tonic, intervals: scale.intervals) }
}

// The scale the chords fit, then the root they center on: how long chords on it sound, counting the first and last
// chord of each block extra since sections tend to start and end on the tonic. Chord quality is left out, since
// recognized power chords come out as major.
// Usually the scale is a major key, and the center its tonic or its relative minor, where the minor key's major V (E
// in A minor) also points at the minor. Another degree makes it a mode (G mixolydian when C major's chords center on
// G), but only when it clearly wins, since songs dwell on their IV and V too; lydian and phrygian are rare enough to
// need even more. A major tonic (mixolydian, lydian) still gives way to a minor chord on the relative minor or the
// dorian degree that sounds a good share of its length: loops like Am G F G (A minor) or Cm E♭ F (C dorian) dwell on
// the major chord, while real mixolydian songs (G F C) hardly use minor chords. When the chords fit harmonic minor clearly better (the raised seventh, G♯ in A minor, and hardly
// the natural one), it is that, or phrygian dominant when the minor key's V is the center.
func estimateKey(_ blocks: [[(name: String, weight: Double)]]) -> MusicKey? {
    let chords = blocks.flatMap { $0 }
    guard let major = estimateMajorKey(chords) else { return nil }
    let bonus = chords.reduce(0) { $0 + $1.weight } / Double(max(chords.count, 1))
    var score = [Double](repeating: 0, count: 12), majorChords = score, minorChords = score
    for block in blocks {
        for (i, chord) in block.enumerated() {
            guard let (root, quality) = parseRoot(Substring(chord.name)) else { continue }
            let weight = chord.weight + (i == 0 || i == block.count - 1 ? bonus : 0)
            score[root] += weight
            if isMinorQuality(quality) { minorChords[root] += weight } else { majorChords[root] += chord.weight }
        }
    }

    let w = chordToneWeights(chords)
    let harmonic = (0..<12).map { MusicKey(tonic: $0, mode: "harmonic minor") }.max { $0.fit(w) < $1.fit(w) }!
    if harmonic.fit(w) >= keyFit(w, majorKey: major) + 0.05 {
        let dominant = (harmonic.tonic + 7) % 12
        return score[dominant] > 1.5 * score[harmonic.tonic] ? MusicKey(tonic: dominant, mode: "phrygian dominant") : harmonic
    }

    let minor = (major + 9) % 12
    let majorScore = score[major], minorScore = score[minor] + majorChords[(minor + 7) % 12] / 2
    var key = minorScore > majorScore ? MusicKey(tonic: minor, mode: "natural minor") : MusicKey(tonic: major, mode: "major")
    var best = 0.0
    for (degree, mode, margin) in [(2, "dorian", 1.5), (4, "phrygian", 2.5), (5, "lydian", 2.5), (7, "mixolydian", 1.5)] {
        let tonic = (major + degree) % 12
        if score[tonic] > margin * max(majorScore, minorScore), score[tonic] > best { (best, key) = (score[tonic], MusicKey(tonic: tonic, mode: mode)) }
    }
    if key.mode == "mixolydian" || key.mode == "lydian" {
        let rival = [MusicKey(tonic: minor, mode: "natural minor"), MusicKey(tonic: (major + 2) % 12, mode: "dorian")]
            .max { minorChords[$0.tonic] < minorChords[$1.tonic] }!
        if minorChords[rival.tonic] >= 0.4 * best { return rival }
    }
    return key
}

// A stretch of the song in one key, with the chords played in it (in caged's chord codes, see cagedChord).
struct KeyRegion {
    let key: MusicKey
    var chords: [String]
}

// The song's key, and any stretch in another key: a block (section, or half a minute of audio) gets a key of its own
// only when the song's key clearly does not fit it and another key does, and a run of such blocks only counts as a
// key change when it lasts `minShare` of the song; shorter ones are borrowed chords or misheard audio. Only real
// `sections` say anything with their first and last chords.
func keyRegions(_ blocks: [(chords: [(name: String, weight: Double)], codes: [String])], sections: Bool, minShare: Double) -> [KeyRegion] {
    let chords = blocks.map { $0.chords }
    guard let overall = estimateKey(sections ? chords : [chords.flatMap { $0 }]) else { return [] }
    let keys = blocks.map { block -> MusicKey in
        let w = chordToneWeights(block.chords)
        let overallFit = overall.fit(w)
        guard overallFit < 0.85, let own = estimateKey([block.chords]) else { return overall }
        let ownFit = own.fit(w)
        return ownFit >= 0.9 && ownFit - overallFit >= 0.2 ? own : overall
    }
    let total = blocks.reduce(0) { $0 + $1.chords.reduce(0) { $0 + $1.weight } }
    var runs: [(key: MusicKey, blocks: [Int])] = []
    for (i, key) in keys.enumerated() {
        if runs.last?.key == key { runs[runs.count - 1].blocks.append(i) } else { runs.append((key, [i])) }
    }
    var regions: [KeyRegion] = []
    for run in runs {
        let weight = run.blocks.reduce(0) { $0 + blocks[$1].chords.reduce(0) { $0 + $1.weight } }
        let key = weight >= minShare * total ? run.key : overall
        let codes = run.blocks.flatMap { blocks[$0].codes }
        if regions.last?.key == key { regions[regions.count - 1].chords += codes } else { regions.append(KeyRegion(key: key, chords: codes)) }
    }
    return regions
}

// The keys in the order the song first plays them, each with the chords to practice over: the main loop of
// everything played in that key, or its first chords when nothing loops.
func practiceCharts(_ regions: [KeyRegion]) -> [(key: MusicKey, chords: [String])] {
    var keys: [MusicKey] = []
    for region in regions where !keys.contains(region.key) { keys.append(region.key) }
    return keys.map { key in
        let seq = dedupe(regions.filter { $0.key == key }.flatMap { $0.chords })
        return (key, mainLoop(seq) ?? Array(seq.prefix(8)))
    }
}

// A chord as caged's Practice panel writes it: an ASCII flat root and one of the chord types its band plays
// (maj is empty, m, 7, m7, maj7, 6, m6, 9, 13, 7#9, 7b9, dim7). Slash basses are dropped and other chords
// played as the nearest of those: sus and add chords as major, half-diminished as m7.
func cagedChord(_ name: String) -> String? {
    let ascii = name.replacingOccurrences(of: "♯", with: "#").replacingOccurrences(of: "♭", with: "b")
    guard let chord = ascii.split(separator: "/").first, let (root, rest) = parseRoot(chord) else { return nil }
    let q = String(rest)
    let quality: String
    if q.hasPrefix("maj") || q.hasPrefix("M") || q.hasPrefix("Δ") {
        quality = q.contains("7") || q.contains("9") || q.contains("13") || q.hasPrefix("Δ") ? "maj7" : ""
    } else if q.hasPrefix("dim") || q.hasPrefix("°") {
        quality = "dim7"
    } else if q.hasPrefix("m") {
        let r = q.dropFirst(q.hasPrefix("min") ? 3 : 1)
        quality = r.hasPrefix("6") ? "m6" : r.hasPrefix("7") || r.hasPrefix("9") || r.hasPrefix("11") ? "m7" : "m"
    } else if q.hasPrefix("7#9") {
        quality = "7#9"
    } else if q.hasPrefix("7b9") {
        quality = "7b9"
    } else if q.hasPrefix("13") {
        quality = "13"
    } else if q.hasPrefix("9") {
        quality = "9"
    } else if q.hasPrefix("7") || q.hasPrefix("11") {
        quality = "7"
    } else if q.hasPrefix("6") {
        quality = "6"
    } else {
        quality = ""
    }
    return flatNames[root] + quality
}

func transpose(_ chord: String, by semitones: Int) -> String {
    chord.split(separator: "/", omittingEmptySubsequences: false).map { part in
        guard let (pc, rest) = parseRoot(part) else { return String(part) }
        return flatNames[(pc + semitones) % 12] + rest
    }.joined(separator: "/")
}

// A link to https://boxed.github.io/caged/ showing the key's scale, with the Practice panel open (`practice=1`)
// on the chart in the key (`key`, `chart`). The tempo is left to the panel: practice usually goes slower than
// the record.
func cagedURL(key: MusicKey, chords: [String]) -> URL? {
    let roots = ["C", "Cs", "D", "Ds", "E", "F", "Fs", "G", "Gs", "A", "As", "B"]
    // A chord as caged's URL writes it: a sharp root, and ♯ in the chord type, as `s` (Cs, Fsm7, A7s9).
    let chart = chords.prefix(16).compactMap { code -> String? in
        guard let (root, rest) = parseRoot(Substring(code)) else { return nil }
        return roots[root] + rest.replacingOccurrences(of: "#", with: "s")
    }
    var comps = URLComponents(string: "https://boxed.github.io/caged/")!
    comps.queryItems = [
        URLQueryItem(name: "root", value: roots[key.tonic]),
        URLQueryItem(name: "scale", value: key.cagedScale),
        URLQueryItem(name: "practice", value: "1"),
        URLQueryItem(name: "key", value: roots[key.tonic]),
        URLQueryItem(name: "chart", value: chart.joined(separator: "-")),
    ]
    return comps.url
}

// Smaller scales first: when two cover the notes equally well, the simpler explanation wins.
// `parent` is how far above the root the major key with the same key signature is, which decides the spelling.
let scales: [(name: String, intervals: [Int], parent: Int)] = [
    ("minor pentatonic", [0, 3, 5, 7, 10], 3), ("major pentatonic", [0, 2, 4, 7, 9], 0),
    ("blues", [0, 3, 5, 6, 7, 10], 3),
    ("natural minor", [0, 2, 3, 5, 7, 8, 10], 3), ("major", [0, 2, 4, 5, 7, 9, 11], 0),
    ("dorian", [0, 2, 3, 5, 7, 9, 10], 10), ("mixolydian", [0, 2, 4, 5, 7, 9, 10], 5),
    ("phrygian", [0, 1, 3, 5, 7, 8, 10], 8), ("harmonic minor", [0, 2, 3, 5, 7, 8, 11], 3),
    ("phrygian dominant", [0, 1, 4, 5, 7, 8, 10], 8), ("lydian", [0, 2, 4, 6, 7, 9, 11], 7),
    ("locrian", [0, 1, 3, 5, 6, 8, 10], 1),
]

func scaleRootName(_ root: Int, scale name: String) -> String {
    let parent = (root + (scales.first { $0.name == name }?.parent ?? 0)) % 12
    return noteName(root, flats: parent == 6 ? tonicUsesFlats(root) : keyUsesFlats(parent))
}

// Duration-weighted pitch classes of all notes, and of the lowest note of each beat (the riff's bass, which
// points at the tonic better than all notes do, since power chords add a fifth to everything).
struct PitchWeights {
    var all = [Double](repeating: 0, count: 12)
    var bass = [Double](repeating: 0, count: 12)

    mutating func add(_ other: PitchWeights) {
        for i in 0..<12 {
            all[i] += other.all[i]
            bass[i] += other.bass[i]
        }
    }
}

func sectionWeights(_ part: TabPart) -> [(name: String, weights: PitchWeights)] {
    var sections: [(name: String, weights: PitchWeights)] = []
    for measure in part.measures {
        if let marker = measure.marker { sections.append((marker.text, PitchWeights())) }
        if sections.isEmpty { sections.append(("Song", PitchWeights())) }
        for beat in (measure.voices ?? []).flatMap({ $0.beats ?? [] }) {
            let d = beat.duration ?? [1, 4]
            let length = Double(d[0]) / Double(max(d[1], 1))
            let pitches = (beat.notes ?? []).compactMap { note -> Int? in
                guard note.rest != true, note.dead != true, let fret = note.fret, let string = note.string,
                      part.tuning.indices.contains(string) else { return nil }
                return part.tuning[string] + fret
            }
            guard let lowest = pitches.min() else { continue }
            let i = sections.count - 1
            let firstNote = sections[i].weights.bass.allSatisfy { $0 == 0 }
            for pitch in pitches { sections[i].weights.all[pitch % 12] += length }
            sections[i].weights.bass[lowest % 12] += length + (firstNote ? 0.5 : 0)
        }
    }
    return sections.filter { $0.weights.all.contains { $0 > 0 } }
}

struct ScaleMatch: Equatable {
    let root: Int
    let name: String
    let approximate: Bool
}

// The scale that covers (nearly) all notes, preferring fewer notes in the scale, then a root the riff's bass sits on.
func detectScale(_ w: PitchWeights) -> ScaleMatch? {
    let total = w.all.reduce(0, +), bassTotal = w.bass.reduce(0, +)
    guard total > 0, bassTotal > 0 else { return nil }
    var best: (score: Double, match: ScaleMatch)?
    var closest: (coverage: Double, match: ScaleMatch)?
    for scale in scales {
        for root in 0..<12 {
            let coverage = scale.intervals.reduce(0) { $0 + w.all[(root + $1) % 12] } / total
            let match = ScaleMatch(root: root, name: scale.name, approximate: coverage < 0.95)
            // Fallback for chromatic riffs: the best-covering scale, but rooted where the riff keeps returning to.
            let closeness = coverage + 0.1 * w.bass[root] / bassTotal
            if closest == nil || closeness > closest!.coverage { closest = (closeness, match) }
            guard coverage >= 0.95 else { continue }
            let score = coverage - 0.01 * Double(scale.intervals.count) + 0.02 * w.bass[root] / bassTotal
            if best == nil || score > best!.score { best = (score, match) }
        }
    }
    return best?.match ?? closest?.match
}

// Tunings that shift every string of a 6-string guitar by the same amount (like Sabbath's C# standard) let players
// think in standard-tuning shapes, so name the scale both as it sounds and as it is fingered.
func describe(_ match: ScaleMatch, tuning: [Int]) -> String {
    let standard = [64, 59, 55, 50, 45, 40]
    var text = "\(scaleRootName(match.root, scale: match.name)) \(match.name)"
    if tuning.count == 6 {
        let offset = tuning[0] - standard[0]
        if offset != 0, (0..<5).allSatisfy({ tuning[$0] - standard[$0] == offset }) {
            text += " (\(scaleRootName(match.root - offset, scale: match.name)) shapes)"
        }
    }
    return match.approximate ? "mostly \(text)" : text
}

struct ScaleReport {
    let trackName: String
    let overall: String?
    let groups: [(scale: String, sections: [String])]
}

func scaleReport(_ part: TabPart) -> ScaleReport? {
    let sections = sectionWeights(part)
    guard !sections.isEmpty else { return nil }
    var all = PitchWeights()
    var groups: [(scale: String, sections: [String])] = []
    for section in sections {
        all.add(section.weights)
        guard let match = detectScale(section.weights) else { continue }
        let text = describe(match, tuning: part.tuning)
        if let i = groups.firstIndex(where: { $0.scale == text }) {
            if !groups[i].sections.contains(section.name) { groups[i].sections.append(section.name) }
        } else {
            groups.append((text, [section.name]))
        }
    }
    return ScaleReport(trackName: part.name, overall: detectScale(all).map { describe($0, tuning: part.tuning) }, groups: groups)
}

// Drop back-to-back repeats of short patterns ("Em7 G Em7 G Dsus4" -> "Em7 G Dsus4") and cap the length.
func summarize(_ chords: [String], limit: Int = 12) -> String {
    var out: [String] = []
    for chord in chords {
        out.append(chord)
        var collapsed = true
        while collapsed {
            collapsed = false
            for p in 1...4 where out.count >= 2 * p && out.suffix(p).elementsEqual(out.suffix(2 * p).prefix(p)) {
                out.removeLast(p)
                collapsed = true
                break
            }
        }
    }
    let shown = out.prefix(limit).joined(separator: " ")
    return out.count > limit ? shown + " …" : shown
}

func normalize(_ s: String) -> String {
    var s = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    s = s.replacingOccurrences(of: "&", with: "and")
    s = String(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    if s.hasPrefix("the") { s = String(s.dropFirst(3)) }
    return s
}

// "Song - Remastered 2011" / "Song (feat. X)" -> "Song"
func cleanTitle(_ title: String) -> String {
    var t = title
    if let r = t.range(of: " - ") { t = String(t[..<r.lowerBound]) }
    t = t.replacingOccurrences(of: #"\s*[\(\[].*?[\)\]]"#, with: "", options: .regularExpression)
    return t.trimmingCharacters(in: .whitespaces)
}

func slug(_ s: String) -> String {
    let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
    let parts = folded.unicodeScalars.split { !CharacterSet.alphanumerics.contains($0) }
    return parts.map { String(String.UnicodeScalarView($0)) }.joined(separator: "-")
}

// Solid guitar pick silhouette, drawn as a template image so it follows the menu bar color.
func pickImage() -> NSImage {
    let image = NSImage(size: NSSize(width: 18, height: 18), flipped: false) { _ in
        let path = NSBezierPath()
        path.move(to: NSPoint(x: 9, y: 1.5))
        path.curve(to: NSPoint(x: 1.5, y: 13), controlPoint1: NSPoint(x: 6, y: 4), controlPoint2: NSPoint(x: 1.5, y: 8.5))
        path.curve(to: NSPoint(x: 9, y: 17), controlPoint1: NSPoint(x: 1.5, y: 16), controlPoint2: NSPoint(x: 5, y: 17))
        path.curve(to: NSPoint(x: 16.5, y: 13), controlPoint1: NSPoint(x: 13, y: 17), controlPoint2: NSPoint(x: 16.5, y: 16))
        path.curve(to: NSPoint(x: 9, y: 1.5), controlPoint1: NSPoint(x: 16.5, y: 8.5), controlPoint2: NSPoint(x: 12, y: 4))
        path.close()
        NSColor.black.setFill()
        path.fill()
        return true
    }
    image.isTemplate = true
    image.accessibilityDescription = "Songsterr tabs"
    return image
}

struct Track: Equatable {
    let artist: String
    let title: String
    let spotifyID: String
    let duration: Double
}

let cacheDir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("se.boxed.tabsfast")
let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("se.boxed.tabsfast")

// Audio analysis results keyed by Spotify track ID. Analysis takes a download and a model run, so results are kept
// in Application Support rather than Caches, which macOS may purge. Only used from the main thread.
final class AnalysisStore {
    private var db: OpaquePointer?

    init(url: URL) {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard sqlite3_open(url.path, &db) == SQLITE_OK else { db = nil; return }
        sqlite3_exec(db, """
            CREATE TABLE IF NOT EXISTS analysis (
                spotify_id TEXT PRIMARY KEY,
                artist TEXT NOT NULL,
                title TEXT NOT NULL,
                result TEXT NOT NULL,
                created_at TEXT NOT NULL DEFAULT CURRENT_TIMESTAMP
            )
            """, nil, nil, nil)
    }

    func get(_ spotifyID: String) -> Data? {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, "SELECT result FROM analysis WHERE spotify_id = ?", -1, &stmt, nil) == SQLITE_OK else { return nil }
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, spotifyID, -1, SQLITE_TRANSIENT)
        guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return nil }
        return Data(String(cString: text).utf8)
    }

    func set(_ spotifyID: String, artist: String, title: String, result: Data) {
        var stmt: OpaquePointer?
        let sql = "INSERT OR REPLACE INTO analysis (spotify_id, artist, title, result) VALUES (?, ?, ?, ?)"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(stmt) }
        for (i, value) in [spotifyID, artist, title, String(decoding: result, as: UTF8.self)].enumerated() {
            sqlite3_bind_text(stmt, Int32(i + 1), value, -1, SQLITE_TRANSIENT)
        }
        sqlite3_step(stmt)
    }
}

let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

func findUV() -> String? {
    let home = FileManager.default.homeDirectoryForCurrentUser.path
    return ["\(home)/.local/bin/uv", "/opt/homebrew/bin/uv", "/usr/local/bin/uv"].first { FileManager.default.isExecutableFile(atPath: $0) }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    var currentTrack: Track?
    var tabsURL: URL?
    var chordsURL: URL?
    var songsterrTitle: String?
    var chordSheet: ChordSheet?
    var audioChords: AudioChords?
    var scales: ScaleReport?
    var analyzing = false
    var lookupTask: URLSessionDataTask?
    var chordsTask: URLSessionDataTask?
    var scalesTask: URLSessionDataTask?
    var analysis: Process?
    let store = AnalysisStore(url: supportDir.appendingPathComponent("analysis.sqlite3"))

    func applicationDidFinishLaunching(_ notification: Notification) {
        let button = statusItem.button!
        button.imagePosition = .imageLeading
        button.target = self
        button.action = #selector(clicked)
        button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        // Hiding the item (isVisible) removes it and re-adds it at the far left, so it stays visible and collapses
        // to zero width instead. The autosave name lets macOS remember where the user dragged it.
        statusItem.autosaveName = "TabsFast"
        statusItem.length = 0

        DistributedNotificationCenter.default().addObserver(
            self,
            selector: #selector(playbackChanged(_:)),
            name: NSNotification.Name("com.spotify.client.PlaybackStateChanged"),
            object: nil
        )
        queryInitialState()
    }

    func applicationWillTerminate(_ notification: Notification) {
        analysis?.terminate()
    }

    @objc func playbackChanged(_ note: Notification) {
        let info = note.userInfo ?? [:]
        let state = info["Player State"] as? String ?? "Stopped"
        let track = Track(
            artist: info["Artist"] as? String ?? "",
            title: info["Name"] as? String ?? "",
            spotifyID: info["Track ID"] as? String ?? "",
            duration: ((info["Duration"] as? NSNumber)?.doubleValue ?? 0) / 1000
        )
        update(state: state, track: track)
    }

    func queryInitialState() {
        let running = NSWorkspace.shared.runningApplications.contains { $0.bundleIdentifier == "com.spotify.client" }
        guard running else { return }
        let source = """
        tell application "Spotify"
            set s to player state as string
            if s is "stopped" then return "Stopped"
            set t to current track
            return s & linefeed & (artist of t) & linefeed & (name of t) & linefeed & (id of t) & linefeed & (duration of t)
        end tell
        """
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error).stringValue else { return }
        let lines = result.components(separatedBy: "\n")
        guard lines.count >= 5 else { return }
        let track = Track(artist: lines[1], title: lines[2], spotifyID: lines[3], duration: (Double(lines[4]) ?? 0) / 1000)
        update(state: lines[0].capitalized, track: track)
    }

    func update(state: String, track: Track) {
        guard state == "Playing" || state == "Paused", !track.title.isEmpty else {
            currentTrack = nil
            reset()
            return
        }
        if track == currentTrack { return }
        currentTrack = track
        reset()
        lookup(track)
    }

    func reset() {
        lookupTask?.cancel()
        chordsTask?.cancel()
        scalesTask?.cancel()
        analysis?.terminate()
        analysis = nil
        tabsURL = nil
        chordsURL = nil
        songsterrTitle = nil
        chordSheet = nil
        audioChords = nil
        scales = nil
        analyzing = false
        refresh()
    }

    func lookup(_ track: Track) {
        let cleaned = cleanTitle(track.title)
        var comps = URLComponents(string: "https://www.songsterr.com/api/songs")!
        comps.queryItems = [
            URLQueryItem(name: "pattern", value: "\(track.artist) \(cleaned)"),
            URLQueryItem(name: "size", value: "20"),
        ]
        let wantArtist = normalize(track.artist)
        let wantTitle = normalize(cleaned)
        lookupTask = URLSession.shared.dataTask(with: comps.url!) { [weak self] data, _, _ in
            var match: SongsterrSong?
            if let data, let songs = try? JSONDecoder().decode([SongsterrSong].self, from: data) {
                match = songs.first { normalize($0.artist) == wantArtist && normalize(cleanTitle($0.title)) == wantTitle }
            }
            DispatchQueue.main.async {
                guard let self, self.currentTrack == track else { return }
                guard let match else { self.analyzeAudio(track); return }
                let base = "https://www.songsterr.com/a/wsa/\(slug(match.artist))-\(slug(match.title))"
                self.tabsURL = URL(string: "\(base)-tab-s\(match.songId)")
                self.songsterrTitle = "\(match.artist) – \(match.title)"
                self.refresh()
                self.lookupScales(songId: match.songId, track: track)
                if match.hasChords == true, let url = URL(string: "\(base)-chords-s\(match.songId)") {
                    self.lookupChords(url: url, track: track)
                } else {
                    self.analyzeAudio(track)
                }
            }
        }
        lookupTask?.resume()
    }

    // Songsterr has no chords API, but the chords page embeds the whole chord sheet as JSON.
    func lookupChords(url: URL, track: Track) {
        chordsTask = URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            let sheet = data.flatMap { String(data: $0, encoding: .utf8) }.flatMap(parseChordSheet)
            DispatchQueue.main.async {
                guard let self, self.currentTrack == track else { return }
                guard let sheet else { self.analyzeAudio(track); return }
                self.chordsURL = url
                self.chordSheet = sheet
                self.refresh()
            }
        }
        chordsTask?.resume()
    }

    // The notes of the riff guitar part, from the same CDN the Songsterr player loads them from.
    func lookupScales(songId: Int, track: Track) {
        let metaURL = URL(string: "https://www.songsterr.com/api/meta/\(songId)")!
        scalesTask = URLSession.shared.dataTask(with: metaURL) { [weak self] data, _, _ in
            guard let data, let meta = try? JSONDecoder().decode(SongMeta.self, from: data), let part = meta.riffTrack,
                  let partURL = URL(string: "https://dqsljvtekg760.cloudfront.net/\(meta.songId)/\(meta.revisionId)/\(meta.image)/\(part).json")
            else { return }
            let task = URLSession.shared.dataTask(with: partURL) { [weak self] data, _, _ in
                let report = data.flatMap { try? JSONDecoder().decode(TabPart.self, from: $0) }.flatMap(scaleReport)
                DispatchQueue.main.async {
                    guard let self, self.currentTrack == track, let report else { return }
                    self.scales = report
                    self.refresh()
                }
            }
            DispatchQueue.main.async {
                guard let self, self.currentTrack == track else { return }
                self.scalesTask = task
                task.resume()
            }
        }
        scalesTask?.resume()
    }

    // No chord chart: find the song on YouTube and recognize the chords from the audio (see analyzer/analyze.py).
    func analyzeAudio(_ track: Track) {
        if let data = store.get(track.spotifyID), let cached = try? JSONDecoder().decode(AudioChords.self, from: data) {
            audioChords = cached
            refresh()
            return
        }
        guard track.duration > 0, track.spotifyID.hasPrefix("spotify:track:"), let uv = findUV(),
              let script = Bundle.main.url(forResource: "analyze", withExtension: "py", subdirectory: "analyzer")
        else { return }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: uv)
        let workDir = cacheDir.appendingPathComponent("work").appendingPathComponent(UUID().uuidString)
        process.arguments = ["run", "--quiet", "--script", script.path, track.artist, cleanTitle(track.title), String(track.duration), workDir.path]
        var env = ProcessInfo.processInfo.environment
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + (env["PATH"] ?? "/usr/bin:/bin")
        process.environment = env
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return }
        analysis = process
        analyzing = true
        refresh()

        DispatchQueue.global().async { [weak self] in
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let result = try? JSONDecoder().decode(AudioChords.self, from: data)
            DispatchQueue.main.async {
                guard let self else { return }
                // Keep finished work even if the track changed meanwhile; an interrupted run has no parseable output.
                if result != nil { self.store.set(track.spotifyID, artist: track.artist, title: track.title, result: data) }
                guard self.currentTrack == track, self.analysis === process else { return }
                self.analysis = nil
                self.analyzing = false
                self.audioChords = result
                self.refresh()
            }
        }
    }

    var loop: [String]? {
        if let chordSheet { return mainLoop(chordSheet.allChords) }
        return audioChords.flatMap { mainLoop($0.spelledSequence) }
    }

    // The fret of the capo, by which the chord sheet's shapes sound higher than written.
    var capoFret: Int {
        guard let capo = chordSheet?.capo, let r = capo.range(of: #"\d+"#, options: .regularExpression) else { return 0 }
        return Int(capo[r]) ?? 0
    }

    // The song's keys as it sounds (a chord sheet's shapes moved up by the capo), from the chord sheet's sections
    // or from half-minute stretches of the recognized chords.
    var regions: [KeyRegion] {
        if let chordSheet {
            let capo = capoFret
            return keyRegions(chordSheet.sections.map { section in
                let chords = section.chords.map { transpose($0, by: capo) }
                return (chords.map { ($0, 1.0) }, chords.compactMap(cagedChord))
            }, sections: true, minShare: 0.1)
        }
        var blocks: [(chords: [(name: String, weight: Double)], codes: [String])] = []
        var blockStart = -Double.infinity
        for segment in audioChords?.segments ?? [] {
            guard segment.count == 4, case .number(let start) = segment[0], case .number(let end) = segment[1],
                  case .text(let name) = segment[2], case .text(let simple) = segment[3] else { continue }
            if start >= blockStart + 30 {
                blocks.append(([], []))
                blockStart = start
            }
            blocks[blocks.count - 1].chords.append((name, end - start))
            if end - start >= 0.6, let code = cagedChord(simple) { blocks[blocks.count - 1].codes.append(code) }
        }
        return keyRegions(blocks, sections: false, minShare: 0.2)
    }

    var keys: [MusicKey] { practiceCharts(regions).map { $0.key } }

    // The pick means there are tabs; the text is the song's key (or keys), or "…" while listening to the song.
    func refresh() {
        let button = statusItem.button!
        button.image = tabsURL != nil ? pickImage() : nil
        let names = keys.map { $0.shortName }
        let text = names.isEmpty ? (analyzing ? "…" : "") : names.joined(separator: ", ")
        button.title = button.image != nil && !text.isEmpty ? " " + text : text
        var tooltip: [String] = []
        if let songsterrTitle { tooltip.append("\(songsterrTitle) on Songsterr") }
        if let capo = chordSheet?.capo { tooltip.append("Capo \(capo)") }
        if let loop { tooltip.append("Main loop: \(accidentals(loop.joined(separator: " ")))") }
        if let overall = scales?.overall { tooltip.append("Scale: \(accidentals(overall))") }
        if analyzing { tooltip.append("Working out the chords from the audio…") }
        if chordSheet == nil, !names.isEmpty { tooltip.append("Key worked out from chords recognized in the audio") }
        button.toolTip = tooltip.isEmpty ? nil : tooltip.joined(separator: "\n")
        statusItem.length = tabsURL != nil || !text.isEmpty ? NSStatusItem.variableLength : 0
    }

    func menuItem(_ title: String, _ action: Selector?) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    func makeMenu() -> NSMenu {
        let menu = NSMenu()
        if let track = currentTrack {
            menu.addItem(menuItem("\(track.artist) – \(track.title)", nil))
            menu.addItem(.separator())
        }
        if let sheet = chordSheet {
            if let capo = sheet.capo { menu.addItem(menuItem("Capo \(capo)", nil)) }
            // Songs repeat sections; list each distinct one once.
            var seen = Set<String>()
            for section in sheet.sections {
                let line = accidentals(summarize(section.chords))
                let title = section.name.isEmpty ? line : "\(section.name): \(line)"
                guard seen.insert(title).inserted else { continue }
                menu.addItem(menuItem(title, #selector(openChords)))
            }
            menu.addItem(.separator())
        } else if analyzing {
            menu.addItem(menuItem("Working out the chords from the audio…", nil))
            menu.addItem(.separator())
        } else if let audioChords, audioChords.segments != nil {
            menu.addItem(menuItem("Chords recognized from the audio", nil))
            menu.addItem(menuItem(accidentals(summarize(audioChords.spelledSequence, limit: 16)), nil))
            menu.addItem(.separator())
        }
        if let scales, !scales.groups.isEmpty {
            menu.addItem(menuItem("Scales in \(scales.trackName)", nil))
            for group in scales.groups {
                let sections = group.sections.count > 4 ? group.sections.prefix(4).joined(separator: ", ") + ", …" : group.sections.joined(separator: ", ")
                menu.addItem(menuItem("\(accidentals(group.scale)): \(sections)", #selector(openTabs)))
            }
            menu.addItem(.separator())
        }
        if tabsURL != nil { menu.addItem(menuItem("Open Tabs", #selector(openTabs))) }
        if chordsURL != nil { menu.addItem(menuItem("Open Chords", #selector(openChords))) }
        if chordSheet == nil, audioChords?.video != nil { menu.addItem(menuItem("Open Analyzed Video", #selector(openVideo))) }
        for chart in practiceCharts(regions) where !chart.chords.isEmpty {
            guard let url = cagedURL(key: chart.key, chords: chart.chords) else { continue }
            let chords = chart.chords.map { accidentals(respell($0, flats: keyUsesFlats(chart.key.majorKey))) }
            let item = menuItem("Practice in \(accidentals(chart.key.name)): \(chords.joined(separator: " "))", #selector(openCaged(_:)))
            item.representedObject = url
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        return menu
    }

    @objc func openTabs() {
        if let url = tabsURL { NSWorkspace.shared.open(url) }
    }

    @objc func openChords() {
        if let url = chordsURL { NSWorkspace.shared.open(url) }
    }

    @objc func openCaged(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { NSWorkspace.shared.open(url) }
    }

    @objc func openVideo() {
        if let url = audioChords?.video.flatMap(URL.init(string:)) { NSWorkspace.shared.open(url) }
    }

    // Left click opens the tabs; without tabs, and on right click, show the menu.
    @objc func clicked() {
        if NSApp.currentEvent?.type == .leftMouseUp, tabsURL != nil {
            openTabs()
            return
        }
        statusItem.menu = makeMenu()
        statusItem.button?.performClick(nil)
        statusItem.menu = nil
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
