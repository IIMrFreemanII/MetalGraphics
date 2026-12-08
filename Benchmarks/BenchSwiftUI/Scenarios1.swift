import BenchKit
import SwiftUI

// MARK: s1

struct StaticScenario: View {
  let lazy: Bool

  var body: some View {
    ScrollView {
      if lazy {
        LazyVStack(alignment: .leading, spacing: 0) { rows }.padding(BenchSpec.padding)
      } else {
        VStack(alignment: .leading, spacing: 0) { rows }.padding(BenchSpec.padding)
      }
    }
    .onAppear { BenchMount.first(step: nil) }
  }

  private var rows: some View {
    ForEach(benchRows) { RowView(row: $0) }
  }
}

// MARK: s2, s8

struct RedrawScenario: View {
  let tuned: Bool
  @State private var animating = false

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Redraw")
      ZStack(alignment: .leading) {
        Circle()
          .fill(Color.accentColor)
          .frame(width: 12, height: 12)
          .offset(x: animating ? BenchSpec.dotTravel : 0)
          .animation(.linear(duration: BenchSpec.dotPeriod).repeatForever(autoreverses: true), value: animating)
      }
      .frame(width: BenchSpec.dotTravel + 12, height: 12, alignment: .leading)
      Rectangle()
        .fill(Color.accentColor)
        .frame(width: animating ? BenchSpec.barMaxWidth : 0, height: 8)
        .animation(.easeInOut(duration: BenchSpec.barPeriod).repeatForever(autoreverses: true), value: animating)
        .frame(maxWidth: .infinity, alignment: .leading)
      ScrollView {
        if tuned {
          StressRows(count: benchOptions.n).equatable().drawingGroup()
        } else {
          StressRows(count: benchOptions.n)
        }
      }
    }
    .padding(BenchSpec.padding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onAppear {
      animating = true
      BenchMount.first(step: nil)
    }
  }
}

/// The stress rows of s2: no inputs but the count, so SwiftUI can skip them.
struct StressRows: View, Equatable {
  let count: Int

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      ForEach(0..<count, id: \.self) { r in
        HStack(spacing: 0) {
          ForEach(0..<BenchSpec.labelsPerRow, id: \.self) { c in
            Text(BenchData.label(row: r, column: c))
              .frame(width: BenchSpec.labelWidth, alignment: .leading)
              .foregroundStyle(.secondary)
          }
        }
      }
    }
  }
}

// MARK: s3

struct AnimationsScenario: View {
  let tuned: Bool
  private let perRow = 40

  var body: some View {
    Group {
      if tuned {
        grid.drawingGroup()
      } else {
        grid
      }
    }
    .padding(BenchSpec.padding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    .onAppear { BenchMount.first(step: nil) }
  }

  private var grid: some View {
    let n = benchOptions.n
    return VStack(alignment: .leading, spacing: BenchSpec.shapeSpacing) {
      ForEach(0..<((n + perRow - 1) / perRow), id: \.self) { row in
        HStack(spacing: BenchSpec.shapeSpacing) {
          ForEach(row * perRow..<min((row + 1) * perRow, n), id: \.self) { Shape(index: $0, count: n) }
        }
      }
    }
  }
}

struct Shape: View {
  let index: Int
  let count: Int
  @State private var animating = false

  var body: some View {
    let hue = Double(index) / Double(max(count, 1))
    RoundedRectangle(cornerRadius: 4)
      .fill(Color.bench(hue: animating ? hue + 0.5 : hue))
      .frame(width: BenchSpec.shapeSize, height: BenchSpec.shapeSize)
      .offset(y: animating ? BenchSpec.shapeTravel : 0)
      .animation(
        .easeInOut(duration: BenchSpec.shapePeriod(index)).repeatForever(autoreverses: true), value: animating
      )
      .onAppear { animating = true }
  }
}
