// Foundation comes with `import MetalGraphicsLib`, as it did through the framework's umbrella
// header: apps and the code the ReactiveUI macros generate use `UUID`, `IndexSet` and the like
// without importing it.
@_exported import Foundation

// The core: renderer, text, theme, input and window host. Apps importing the library get it too.
@_exported import MetalGraphicsCore
