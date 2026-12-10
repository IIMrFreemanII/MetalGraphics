import Darwin
import Foundation
import MachO

/// The images loaded in the process, for the Profiler to symbolicate samples with.
public enum ProfilerImages {
  /// Every loaded image: its path, UUID, where its header is and the size of its `__TEXT` segment.
  public static func snapshot() -> [ProfilerChunk.Image] {
    var images: [ProfilerChunk.Image] = []
    let count = _dyld_image_count()
    images.reserveCapacity(Int(count))
    for index in 0..<count {
      guard let header = _dyld_get_image_header(index), let name = _dyld_get_image_name(index) else { continue }
      let raw = UnsafeRawPointer(header)
      guard raw.load(as: UInt32.self) == UInt32(MH_MAGIC_64) else { continue }
      let commands = Int(raw.load(fromByteOffset: MemoryLayout.offset(of: \mach_header_64.ncmds)!, as: UInt32.self))
      var offset = MemoryLayout<mach_header_64>.size
      var uuid: UUID?
      var textSize: UInt64 = 0
      for _ in 0..<commands {
        let command = raw.load(fromByteOffset: offset, as: load_command.self)
        if command.cmdsize < UInt32(MemoryLayout<load_command>.size) { break }
        if command.cmd == UInt32(LC_UUID) {
          uuid = UUID(uuid: raw.loadUnaligned(fromByteOffset: offset, as: uuid_command.self).uuid)
        } else if command.cmd == UInt32(LC_SEGMENT_64) {
          let segment = raw.loadUnaligned(fromByteOffset: offset, as: segment_command_64.self)
          let isText = withUnsafeBytes(of: segment.segname) { bytes in
            bytes.prefix(while: { $0 != 0 }).elementsEqual("__TEXT".utf8)
          }
          if isText { textSize = segment.vmsize }
        }
        offset += Int(command.cmdsize)
      }
      images.append(ProfilerChunk.Image(
        path: String(cString: name), uuid: uuid?.uuidString ?? "", address: UInt64(UInt(bitPattern: raw)), size: textSize))
    }
    return images
  }

  /// An `images` chunk of the current snapshot, ready to enqueue.
  public static func chunk() -> [UInt8] {
    var out: [UInt8] = []
    ProfilerFormat.appendJSON(.images, self.snapshot(), to: &out)
    return out
  }
}
