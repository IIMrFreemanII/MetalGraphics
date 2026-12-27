import Foundation

extension AutomationHost {
  /// Answers requests from the standard input until it ends: one JSON object a line, each with an `id` that its answer has too. `SessionServer` starts an app
  /// this way. What the app prints meanwhile goes to the standard error, so that nothing but answers comes out here.
  public static func serve() async {
    let answers = dup(1)
    dup2(2, 1)
    let (lines, given) = AsyncStream.makeStream(of: String.self)
    Thread.detachNewThread {
      while let line = readLine() { given.yield(line) }
      given.finish()
    }
    for await line in lines {
      let request = (try? JSONDecoder().decode(AutomationValue.self, from: Data(line.utf8))) ?? .null
      let answer: AutomationValue = ["id": request["id"], "answer": await respond(request)]
      guard var data = try? JSONEncoder().encode(answer) else { continue }
      data.append(10)
      let sent = data.withUnsafeBytes { bytes in
        var done = 0
        while done < bytes.count {
          let count = write(answers, bytes.baseAddress! + done, bytes.count - done)
          if count <= 0 { return false }
          done += count
        }
        return true
      }
      if !sent { return }
    }
  }
}
