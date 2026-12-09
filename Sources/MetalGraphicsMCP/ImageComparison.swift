import Foundation
import MetalGraphicsAutomationProtocol

/// Compare decoded pixels, so PNG metadata and compression do not affect the result. The numbers
/// come from the shared `ImageComparison` (also the Immediate Storybook report's).
func compareImage(_ base64: String, reference path: String, tolerance: Double) throws -> AutomationValue {
  guard tolerance.isFinite, (0...255).contains(tolerance), let bytes = Data(base64Encoded: base64) else {
    throw AutomationError("comparison", "Invalid image or tolerance (expected 0...255)")
  }
  let result: ImageComparison.Result
  do {
    result = try ImageComparison.compare(
      actual: bytes, reference: URL(fileURLWithPath: path),
      options: .init(tolerance: tolerance, mode: .exact, wantRegions: true))
  } catch ImageComparison.Failure.undecodable {
    throw AutomationError("comparison", "Cannot decode image or image exceeds the pixel limit")
  }
  guard !result.sizeDiffers else {
    throw AutomationError("image_mismatch", "Image dimensions differ", details: [
      "actual": [.number(Double(result.actualSize.width)), .number(Double(result.actualSize.height))],
      "reference": [.number(Double(result.referenceSize.width)), .number(Double(result.referenceSize.height))]])
  }
  var value: [String: AutomationValue] = [
    "passed": .bool(result.passed), "differentPixels": .number(Double(result.differentPixels)),
    "maxChannelDifference": .number(Double(result.maxChannelDifference)), "meanChannelDifference": .number(result.meanChannelDifference)]
  if !result.regions.isEmpty {
    value["regions"] = .array(result.regions.map {
      ["x": .number(Double($0.x)), "y": .number(Double($0.y)), "width": .number(Double($0.width)), "height": .number(Double($0.height))]
    })
  }
  return .object(value)
}
