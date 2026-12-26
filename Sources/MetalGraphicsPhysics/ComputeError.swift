public enum ComputeError: Error {
  case unavailable, allocation, invalidBatch
  case failed(String)
}
