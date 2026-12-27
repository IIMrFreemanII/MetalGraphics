public func bulge(_ p: inout KernelPoint, _ u: KernelControls) {
  let offset = p[.activation] * u.amount
  p.position = p.restPosition + p.restNormal * offset
}
/// What `@GeometryKernel` makes of `bulge` where there are macros.
public func bulgeKernel() -> PointProgram {
  PointProgram { p, u in
    let offset = p[.activation] * u.amount
    p.position = p.restPosition + p.restNormal * offset
  }
}
