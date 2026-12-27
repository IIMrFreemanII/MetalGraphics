@attached(peer, names: suffixed(Kernel))
public macro GeometryKernel(_ domain: KernelDomain) =
  #externalMacro(module: "GeometryKernelPlugin", type: "GeometryMacro")

@GeometryKernel(.point)
public func bulge(_ p: inout KernelPoint, _ u: KernelControls) {
  let offset = p[.activation] * u.amount
  p.position = p.restPosition + p.restNormal * offset
}
