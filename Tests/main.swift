import Foundation

func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

let quiet = Array(repeating: Float(0), count: 1600)
let speech = Array(repeating: Float(0.15), count: 1600)
var a = PhraseAssembler()
for _ in 0..<20 { expect(a.ingest(quiet).isEmpty, "Silence must not create captions") }
var jobs = [PhraseJob]()
for _ in 0..<18 { jobs += a.ingest(speech) }
expect(jobs.contains(where: { !$0.final && $0.id == 0 }), "Show a draft before the speaker stops")
for _ in 0..<6 { jobs += a.ingest(quiet) }
expect(jobs.filter { $0.final }.count == 1, "One final update per phrase")
expect(jobs.last?.id == 0, "Final must replace its draft")
for _ in 0..<6 { _ = a.ingest(speech) }
let next = a.finish()
expect(next?.id == 1 && next?.final == true, "Stop flushes the next phrase independently")
expect(a.finish() == nil, "Stop cannot duplicate a caption")
var b = PhraseAssembler()
var long = [PhraseJob]()
for _ in 0..<75 { long += b.ingest(speech) }
expect(long.contains(where: { $0.final }), "Long speech must be split automatically")
expect(long.allSatisfy { $0.samples.count <= 96_000 }, "Bound the decoded audio window")
print("Phrase assembler checks passed")
