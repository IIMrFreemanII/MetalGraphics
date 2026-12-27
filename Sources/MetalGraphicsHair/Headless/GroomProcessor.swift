import Foundation
import simd

extension GroomCook {
  /// Without a GPU the processor works the hair out, which takes seconds for much of it.
  public convenience init() { self.init(GroomProcessor()) }
}

/// The steps of a groom on the processor, by the Swift that the tests hold the shaders to.
final class GroomProcessor: GroomWorker {
  func run(_ job: GroomJob) throws -> (HairStrands, Double) { (try HairStrands(GroomKernel.run(job), perHair: job.points), 0) }
  func follow(_ hair: Groomed, _ turns: [simd_float4x4], _ skin: [SIMD3<Float>]) throws -> HairStrands {
    try HairStrands(GroomKernel.follow(hair.strands, hair.follow, turns, skin), perHair: hair.strands.points)
  }
  func begin(_ guides: HairGuides, _ a: HairMoment, _ b: HairMoment, _ numbers: HairNumbers) -> HairState { HairProcessor.begin(guides, a, b, numbers) }
  func move(_ guides: HairGuides, _ state: HairState, _ a: HairMoment, _ b: HairMoment, _ ticks: [HairNumbers]) -> (HairState, Double) { HairProcessor.move(guides, state, a, b, ticks) }
  func carry(_ hair: Groomed, _ guides: HairGuides, _ state: HairState, _ now: HairMoment, _ skin: [SIMD3<Float>], _ into: HairTurn, _ out: HairTurn) throws -> HairStrands {
    try HairProcessor.carry(hair, guides, state, now, skin, into, out)
  }
}
