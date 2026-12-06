import SwiftUI

/// A bounded vector atlas shared by app and widgets. Heat represents duration
/// of explicitly tagged sessions, never activation, muscle recovery or injury.
struct MuscleBodyMap: View {
  let coverage: [MuscleExposure]
  var selected: MuscleGroup? = nil
  var onSelect: ((MuscleGroup) -> Void)? = nil
  var compact = false
  var period: MuscleHeatmapPeriod = .month
  var showsLegend = true
  var showsRanking = true
  @Environment(\.colorScheme) private var scheme
  private var ink: Color { AtlasPalette.ink(dark: scheme == .dark) }
  private var scale: MuscleHeatmapScale { MuscleHeatmapScale(coverage: coverage, period: period) }

  var body: some View {
    VStack(spacing: compact ? 5 : 10) {
      HStack(alignment: .center, spacing: compact ? 8 : 14) {
        figure(back: false)
        figure(back: true)
        if showsRanking { ranking.frame(maxWidth: compact ? 112 : 150, alignment: .leading) }
      }.frame(maxWidth: .infinity, maxHeight: .infinity)
      if showsLegend { legend }
    }.accessibilityElement(children: .contain)
  }
  private func figure(back: Bool) -> some View {
    VStack(spacing: 3) {
      ZStack {
        AtlasRegistration().stroke(ink.opacity(0.12), style: StrokeStyle(lineWidth: 0.5, dash: [2, 3]))
        AtlasSilhouette().fill(ink.opacity(0.045))
        AtlasSilhouette().stroke(ink.opacity(0.26), lineWidth: 0.65)
        ForEach(visibleGroups(back: back)) { group in
          AtlasMuscleRegion(group: group, back: back,
            exposure: coverage.first { $0.group == group }, intensity: scale.intensity(for: group),
            selected: selected == group, period: period, onSelect: onSelect, ink: ink)
        }
        AtlasLandmarks(back: back).stroke(ink.opacity(0.22), lineWidth: 0.6)
      }.aspectRatio(200.0 / 420.0, contentMode: .fit)
      Text(back ? "02 / POSTERIOR" : "01 / ANTERIOR")
        .font(.system(size: compact ? 7 : 8, weight: .medium, design: .monospaced))
        .tracking(compact ? 0.4 : 1).foregroundStyle(ink.opacity(0.6)).lineLimit(1)
    }.frame(maxWidth: .infinity, maxHeight: .infinity)
  }
  private func visibleGroups(back: Bool) -> [MuscleGroup] {
    back ? [.back, .shoulders, .arms, .hamstrings, .glutes, .calves] : [.chest, .shoulders, .arms, .core, .quads, .calves]
  }
  private var ranking: some View {
    VStack(alignment: .leading, spacing: compact ? 6 : 12) {
      Text("MOST TAGGED / \(period.days)D").font(.system(size: compact ? 7 : 9, weight: .semibold, design: .monospaced)).tracking(0.5)
        .foregroundStyle(ink.opacity(0.55))
      ForEach(Array(scale.ranked.prefix(compact ? 2 : 3).enumerated()), id: \.element.id) { index, exposure in
        rankingRow(exposure, index: index)
      }
      if scale.ranked.isEmpty {
        Text("No tagged volume").font(.system(size: compact ? 9 : 11)).foregroundStyle(ink.opacity(0.6))
      }
      if !compact {
        Text("Associated session time\nMultiple tags can overlap")
          .font(.system(size: 9)).foregroundStyle(ink.opacity(0.5)).fixedSize(horizontal: false, vertical: true)
      }
    }
  }
  private func rankingRow(_ exposure: MuscleExposure, index: Int) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 4) {
        Text(String(format: "%02d", index + 1)).foregroundStyle(ink.opacity(0.45))
        Text(exposure.group.latinName).foregroundStyle(ink)
      }.font(.system(size: compact ? 9 : 11, weight: .medium)).lineLimit(2)
      Text("\((exposure.minutes(in: period) ?? 0).formatted(.number.precision(.fractionLength(0)))) tagged min")
        .font(.system(size: compact ? 8 : 10, design: .monospaced)).foregroundStyle(AtlasPalette.heat(1))
    }
  }
  private var legend: some View {
    VStack(spacing: 3) {
      HStack(spacing: 6) {
        Text("RELATIVE TAGGED TIME / \(period.days)D")
        Spacer(minLength: 0)
        Circle().fill(ink.opacity(0.13)).frame(width: 5, height: 5)
        Text("Unknown")
      }.font(.system(size: compact ? 7 : 8, weight: .medium, design: .monospaced)).foregroundStyle(ink.opacity(0.65))
      HStack(spacing: 6) {
        Text("0")
        Capsule().fill(LinearGradient(colors: [AtlasPalette.heat(0), AtlasPalette.heat(0.5), AtlasPalette.heat(1)], startPoint: .leading, endPoint: .trailing))
          .frame(height: compact ? 3 : 4)
        Text(scale.maximumMinutes.map { "\($0.formatted(.number.precision(.fractionLength(0)))) min" } ?? "—")
      }.font(.system(size: compact ? 7 : 8, design: .monospaced)).foregroundStyle(ink.opacity(0.6))
    }.accessibilityLabel("Heat intensity is relative associated session time over \(period.days) days. Grey means volume unavailable. A missing tag does not mean an untrained muscle.")
  }
}
private enum AtlasPalette {
  static func ink(dark: Bool) -> Color {
    dark ? Color(red: 0.95, green: 0.91, blue: 0.83) : Color(red: 0.09, green: 0.16, blue: 0.25)
  }
  static func heat(_ intensity: Double) -> Color {
    let value = min(1, max(0, intensity))
    return Color(red: 0.16 + value * 0.84, green: 0.34 + value * 0.28, blue: 0.28 - value * 0.04)
  }
}
private struct AtlasMuscleRegion: View {
  let group: MuscleGroup
  let back: Bool
  let exposure: MuscleExposure?
  let intensity: Double?
  let selected: Bool
  let period: MuscleHeatmapPeriod
  let onSelect: ((MuscleGroup) -> Void)?
  let ink: Color
  private var shape: AtlasRegion { AtlasRegion(group: group, back: back) }
  private var heat: Color { intensity.map(AtlasPalette.heat) ?? ink.opacity(0.10) }
  private var description: String {
    let volume = exposure?.minutes(in: period).map { "\($0.formatted(.number.precision(.fractionLength(0)))) associated session minutes in \(period.days) days" } ?? "Tagged volume unavailable"
    return "\(group.latinName), \(group.rawValue), \(volume). \(exposure?.status ?? "Review coverage unavailable")"
  }
  private var region: some View {
    shape.fill(LinearGradient(colors: [heat.opacity(0.75), heat, heat.opacity(0.85)], startPoint: .topLeading, endPoint: .bottomTrailing))
      .overlay { AtlasFibres(group: group, back: back).stroke(ink.opacity(intensity == nil ? 0.08 : 0.22), lineWidth: 0.45).clipShape(shape) }
      .overlay { shape.stroke(selected ? ink : ink.opacity(0.40), lineWidth: selected ? 1.6 : 0.6) }
      .contentShape(shape).accessibilityLabel(description)
  }
  @ViewBuilder var body: some View {
    if let onSelect {
      region.onTapGesture { onSelect(group) }.accessibilityAddTraits(.isButton).accessibilityAction { onSelect(group) }
    } else { region }
  }
}

// Curved superficial forms use one 200 × 420 canvas. Grouped review tags remain
// a schematic; HealthKit does not measure activation of these individual forms.
private struct AtlasSilhouette: Shape {
  func path(in rect: CGRect) -> Path {
    let half = atlasContour([100, 49], [
      [87, 47, 83, 55, 80, 60], [66, 61, 51, 65, 46, 78], [41, 89, 45, 104, 39, 125],
      [34, 139, 35, 151, 31, 167], [26, 180, 20, 199, 18, 211], [15, 222, 18, 234, 23, 234],
      [29, 233, 32, 224, 34, 214], [37, 199, 45, 184, 49, 169], [55, 152, 58, 139, 61, 119],
      [64, 143, 66, 157, 65, 176], [63, 190, 61, 203, 65, 224], [66, 253, 68, 274, 73, 301],
      [72, 315, 69, 335, 72, 356], [73, 372, 78, 385, 75, 394], [73, 399, 65, 404, 69, 411],
      [74, 415, 85, 413, 94, 412], [98, 409, 96, 398, 95, 389], [94, 376, 98, 355, 98, 336],
      [100, 318, 98, 301, 99, 280], [99, 261, 96, 244, 100, 234]
    ])
    var path = bilateral(half)
    path.addEllipse(in: CGRect(x: 84, y: 7, width: 32, height: 39))
    return fitted(path, in: rect)
  }
}
private struct AtlasRegion: Shape {
  let group: MuscleGroup
  let back: Bool
  func path(in rect: CGRect) -> Path {
    var path = Path()
    for contour in contours { path.addPath(atlasContour(contour.start, contour.curves)) }
    return fitted(bilateral(path), in: rect)
  }
  private var contours: [(start: [CGFloat], curves: [[CGFloat]])] {
    switch (group, back) {
    case (.chest, false): return [
      ([67, 76], [[77, 67, 86, 72, 98, 77], [98, 85, 98, 90, 97, 97], [83, 101, 72, 96, 65, 89], [65, 83, 66, 80, 67, 76]]),
      ([66, 92], [[76, 100, 87, 103, 97, 100], [98, 107, 97, 113, 95, 116], [82, 120, 72, 113, 66, 105], [65, 101, 65, 97, 66, 92]])]
    case (.back, true): return [
      ([98, 53], [[90, 54, 80, 60, 74, 68], [78, 80, 88, 94, 98, 107], [99, 88, 99, 68, 98, 53]]),
      ([71, 79], [[80, 80, 87, 97, 96, 111], [91, 119, 83, 126, 77, 125], [69, 115, 67, 94, 71, 79]]),
      ([67, 119], [[77, 125, 87, 131, 94, 137], [94, 151, 96, 168, 96, 181], [85, 184, 76, 176, 70, 159], [65, 145, 64, 132, 67, 119]]),
      ([98, 114], [[91, 131, 91, 156, 94, 179], [95, 183, 97, 183, 98, 181], [99, 156, 99, 134, 98, 114]])]
    case (.shoulders, _): return [
      ([65, 66], [[54, 65, 47, 72, 47, 83], [46, 92, 50, 99, 55, 103], [61, 97, 63, 84, 65, 66]]),
      ([67, 69], [[73, 76, 69, 90, 59, 101], [62, 89, 65, 77, 67, 69]])]
    case (.arms, false): return [
      ([49, 103], [[58, 102, 60, 107, 57, 122], [55, 138, 50, 150, 43, 154], [38, 144, 42, 118, 49, 103]]),
      ([58, 108], [[62, 117, 58, 139, 50, 154], [51, 139, 56, 123, 58, 108]]),
      ([36, 158], [[40, 155, 43, 159, 42, 170], [39, 187, 32, 204, 26, 214], [22, 207, 27, 182, 36, 158]]),
      ([43, 164], [[44, 178, 36, 197, 31, 206], [33, 191, 38, 174, 43, 164]])]
    case (.arms, true): return [
      ([49, 103], [[56, 102, 60, 108, 58, 121], [55, 138, 50, 151, 43, 155], [38, 143, 42, 119, 49, 103]]),
      ([53, 108], [[53, 126, 47, 146, 44, 151], [45, 131, 47, 117, 53, 108]]),
      ([35, 158], [[42, 155, 44, 162, 41, 175], [38, 189, 32, 205, 26, 214], [23, 204, 28, 179, 35, 158]])]
    case (.core, false): return coreContours
    case (.quads, false): return [
      ([71, 219], [[79, 223, 82, 237, 82, 252], [80, 273, 77, 289, 75, 300], [68, 290, 67, 269, 66, 251], [65, 237, 67, 225, 71, 219]]),
      ([84, 223], [[92, 226, 96, 238, 95, 253], [94, 271, 88, 289, 81, 295], [80, 277, 84, 251, 84, 223]]),
      ([95, 260], [[100, 274, 99, 292, 96, 303], [89, 305, 83, 301, 82, 297], [87, 286, 92, 275, 95, 260]])]
    case (.hamstrings, true): return [
      ([69, 232], [[76, 230, 81, 238, 82, 255], [81, 272, 76, 292, 75, 303], [68, 293, 66, 271, 67, 252], [67, 243, 68, 236, 69, 232]]),
      ([83, 234], [[91, 231, 96, 238, 96, 253], [94, 272, 89, 294, 83, 303], [81, 283, 85, 256, 83, 234]]),
      ([97, 245], [[99, 263, 100, 285, 96, 305], [91, 304, 88, 301, 88, 298], [93, 279, 95, 263, 97, 245]])]
    case (.glutes, true): return [
      ([71, 188], [[81, 182, 92, 182, 98, 190], [99, 198, 96, 203, 89, 205], [79, 207, 70, 204, 66, 209], [65, 201, 68, 191, 71, 188]]),
      ([67, 211], [[74, 202, 88, 205, 98, 199], [101, 213, 97, 225, 86, 231], [76, 235, 67, 229, 66, 220], [65, 217, 65, 214, 67, 211]])]
    case (.calves, true): return [
      ([76, 315], [[82, 308, 87, 315, 88, 330], [87, 344, 82, 355, 77, 360], [72, 350, 71, 328, 76, 315]]),
      ([89, 314], [[96, 317, 97, 329, 95, 342], [94, 351, 89, 359, 84, 365], [80, 352, 89, 331, 89, 314]]),
      ([76, 354], [[82, 365, 87, 367, 92, 354], [94, 365, 87, 381, 86, 392], [81, 391, 77, 375, 76, 354]])]
    case (.calves, false): return [
      ([76, 316], [[82, 314, 84, 328, 82, 346], [82, 358, 78, 372, 78, 380], [73, 368, 71, 337, 76, 316]]),
      ([91, 319], [[96, 328, 97, 343, 93, 357], [90, 371, 87, 383, 86, 391], [82, 375, 89, 340, 91, 319]])]
    default: return []
    }
  }
  private var coreContours: [(start: [CGFloat], curves: [[CGFloat]])] {
    var result: [(start: [CGFloat], curves: [[CGFloat]])] = []
    for index in 0..<4 {
      let y = CGFloat(120 + index * 16), left = CGFloat(84 - min(index, 2))
      result.append(([left, y], [[left + 4, y - 3, 93, y - 2, 98, y], [99, y + 4, 99, y + 8, 98, y + 12], [93, y + 14, left + 3, y + 14, left, y + 10], [left - 1, y + 6, left - 1, y + 3, left, y]]))
    }
    result.append(([67, 116], [[72, 120, 78, 121, 80, 128], [79, 145, 80, 163, 86, 182], [77, 185, 70, 172, 67, 159], [64, 143, 65, 126, 67, 116]]))
    return result
  }
}
private struct AtlasFibres: Shape {
  let group: MuscleGroup
  let back: Bool
  func path(in rect: CGRect) -> Path {
    var path = Path()
    for index in 0..<9 {
      let step = CGFloat(index)
      switch group {
      case .chest: fibre(&path, [66, 78 + step * 3], [80, 73 + step * 5], [98, 78 + step * 5])
      case .back:
        fibre(&path, [75, 65 + step * 5], [86, 73 + step * 6], [99, 94 + step * 5])
        fibre(&path, [66, 119 + step * 4], [79, 143 + step * 4], [97, 156 + step * 4])
      case .shoulders: fibre(&path, [49 + step * 2, 67], [48 + step * 3, 82], [54 + step, 104])
      case .arms:
        fibre(&path, [46 + step * 1.5, 101], [37 + step * 2, 126], [43 + step, 155])
        fibre(&path, [34 + step, 157], [25 + step, 183], [25 + step * 0.6, 215])
      case .core:
        fibre(&path, [66, 123 + step * 7], [73, 131 + step * 7], [85, 136 + step * 7])
        fibre(&path, [84, 122 + step * 7], [91, 120 + step * 7], [98, 122 + step * 7])
      case .quads, .hamstrings: fibre(&path, [69 + step * 3, 223], [66 + step * 3, 260], [75 + step * 2.5, 305])
      case .glutes: fibre(&path, [67, 190 + step * 3], [78, 185 + step * 5], [100, 190 + step * 4])
      case .calves: fibre(&path, [73 + step * 3, 312], [69 + step * 3, 347], [83 + step * 0.5, 392])
      }
    }
    return fitted(bilateral(path), in: rect)
  }
}
private struct AtlasRegistration: Shape {
  func path(in rect: CGRect) -> Path {
    var path = Path()
    for y: CGFloat in [64, 184, 307, 397] { path.move(to: CGPoint(x: 7, y: y)); path.addLine(to: CGPoint(x: 193, y: y)) }
    path.move(to: CGPoint(x: 100, y: 0)); path.addLine(to: CGPoint(x: 100, y: 420))
    return fitted(path, in: rect)
  }
}
private struct AtlasLandmarks: Shape {
  let back: Bool
  func path(in rect: CGRect) -> Path {
    var path = Path()
    for x: CGFloat in [83, 117] { path.addEllipse(in: CGRect(x: x - 6, y: 303, width: 12, height: 11)) }
    if !back {
      fibre(&path, [84, 58], [89, 69], [99, 71])
      fibre(&path, [68, 186], [82, 185], [99, 214])
    } else { fibre(&path, [99, 56], [101, 119], [100, 184]) }
    return fitted(back ? path : bilateral(path), in: rect)
  }
}
private func atlasContour(_ start: [CGFloat], _ curves: [[CGFloat]]) -> Path {
  var path = Path()
  path.move(to: CGPoint(x: start[0], y: start[1]))
  for curve in curves {
    path.addCurve(to: CGPoint(x: curve[4], y: curve[5]), control1: CGPoint(x: curve[0], y: curve[1]), control2: CGPoint(x: curve[2], y: curve[3]))
  }
  path.closeSubpath()
  return path
}
private func fibre(_ path: inout Path, _ start: [CGFloat], _ control: [CGFloat], _ end: [CGFloat]) {
  path.move(to: CGPoint(x: start[0], y: start[1]))
  path.addQuadCurve(to: CGPoint(x: end[0], y: end[1]), control: CGPoint(x: control[0], y: control[1]))
}
private func bilateral(_ left: Path) -> Path {
  var path = left
  path.addPath(left.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: 200, ty: 0)))
  return path
}
private func fitted(_ path: Path, in rect: CGRect) -> Path {
  path.applying(CGAffineTransform(a: rect.width / 200, b: 0, c: 0, d: rect.height / 420, tx: rect.minX, ty: rect.minY))
}
