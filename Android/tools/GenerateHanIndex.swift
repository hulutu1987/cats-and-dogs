// Run from Android with "swift tools/GenerateHanIndex.swift" when updating
// the Android 9 fallback. Newer phones use their own ICU transliterator.
import Foundation

let characters = (0x3400...0x9FFF).map { String(UnicodeScalar($0)!) }
let syllables = characters.joined(separator: "\n")
    .applyingTransform(.toLatin, reverse: false)!
    .applyingTransform(.stripDiacritics, reverse: false)!
    .components(separatedBy: "\n")
precondition(syllables.count == characters.count)
let output = syllables.map { $0.range(of: "^[a-z]+$", options: .regularExpression) == nil ? "-" : $0 }
precondition(output[0x84dd - 0x3400] == "lan")
try output.joined(separator: " ").write(toFile: "app/src/main/assets/han-search.txt", atomically: true, encoding: .utf8)
