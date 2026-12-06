import SwiftUI

/// A small vector atlas shared by the app and widgets. Highlights describe
/// reviewed training exposure, never physiological recovery or injury risk.
struct MuscleBodyMap: View {
  let coverage: [MuscleExposure]
  var selected: MuscleGroup? = nil
  var onSelect: ((MuscleGroup) -> Void)? = nil
  var compact = false
  @Environment(\.colorScheme) private var scheme
  private var ink: Color { scheme == .dark ? Color(red: 0.95, green: 0.91, blue: 0.83) : Color(red: 0.09, green: 0.16, blue: 0.25) }
  var body: some View {
    HStack(spacing: compact ? 8 : 18) {
      figure(back: false)
      figure(back: true)
    }.accessibilityElement(children: .contain)
  }
  private func figure(back: Bool) -> some View {
    VStack(spacing: 5) {
      GeometryReader { geometry in
        ZStack {
          BodySilhouette().fill(ink.opacity(0.045))
          BodySilhouette().stroke(ink.opacity(0.22), lineWidth: 1)
          ForEach(visibleGroups(back: back)) { group in region(group, back: back) }
        }.frame(width: geometry.size.width, height: geometry.size.height)
      }.aspectRatio(0.50, contentMode: .fit)
      if !compact { Text(back ? "POSTERIOR" : "ANTERIOR").font(.caption2.monospaced().weight(.semibold)).tracking(2).foregroundStyle(ink.opacity(0.65)) }
    }
  }
  private func visibleGroups(back: Bool) -> [MuscleGroup] {
    back ? [.back, .shoulders, .arms, .hamstrings, .glutes, .calves] : [.chest, .shoulders, .arms, .core, .quads, .calves]
  }
  @ViewBuilder private func region(_ group: MuscleGroup, back: Bool) -> some View {
    let shape = MuscleRegion(group: group, back: back)
    let value = coverage.first { $0.group == group }
    let color: Color = {
      switch value?.state ?? .unknown {
      case .recent: return Color(red: 0.94, green: 0.48, blue: 0.22)
      case .earlier: return Color(red: 0.70, green: 0.45, blue: 0.27)
      case .noRecentTags: return Color(red: 0.25, green: 0.40, blue: 0.32).opacity(0.60)
      case .unknown: return ink.opacity(0.10)
      }
    }()
    let content = shape.fill(color)
      .overlay { shape.stroke(selected == group ? ink : ink.opacity(0.20), lineWidth: selected == group ? 2.5 : 0.7) }
      .contentShape(shape)
      .accessibilityLabel("\(group.latinName), \(group.rawValue), \(value?.status ?? "Review coverage unavailable")")
    if let onSelect {
      content.onTapGesture { onSelect(group) }
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { onSelect(group) }
    } else { content }
  }
}

private struct BodySilhouette: Shape {
  func path(in rect: CGRect) -> Path {
    var p = Path()
    p.addEllipse(in: CGRect(x: 82, y: 6, width: 36, height: 40))
    polygon(&p, [[87,46],[113,46],[118,57],[141,63],[153,87],[161,130],[167,160],[176,193],[167,204],[154,194],[145,164],[133,120],[132,167],[135,194],[129,260],[126,306],[123,348],[135,365],[107,365],[102,329],[100,273],[98,329],[93,365],[65,365],[77,348],[74,306],[71,260],[65,194],[68,167],[67,120],[55,164],[46,194],[33,204],[24,193],[33,160],[39,130],[47,87],[59,63],[82,57]])
    return p.applying(CGAffineTransform(scaleX: rect.width / 200, y: rect.height / 380))
  }
}

private struct MuscleRegion: Shape {
  let group: MuscleGroup
  let back: Bool
  func path(in rect: CGRect) -> Path {
    var p = Path()
    var regions: [[[Double]]] = []
    switch (group, back) {
    case (.chest, false): regions = [[[73,68],[98,73],[97,108],[70,100]]]
    case (.back, true): regions = [[[77,60],[98,51],[98,108],[74,144],[70,103]], [[76,145],[98,116],[98,169],[81,173]]]
    case (.shoulders, _): regions = [[[61,65],[73,63],[69,94],[51,97],[52,83]]]
    case (.arms, _): regions = [[[51,102],[66,101],[61,143],[46,148]], [[46,154],[59,151],[47,189],[36,194]]]
    case (.core, false): regions = [[[76,110],[97,115],[97,165],[81,174],[72,145]]]
    case (.quads, false): regions = [[[75,184],[97,188],[94,253],[74,256],[70,214]]]
    case (.hamstrings, true): regions = [[[74,214],[96,214],[94,255],[75,259],[70,239]]]
    case (.glutes, true): regions = [[[78,174],[98,177],[97,210],[74,212],[68,193]]]
    case (.calves, _): regions = [[[77,268],[94,269],[92,306],[86,330],[78,315],[74,294]]]
    default: break
    }
    for points in regions {
      polygon(&p, points)
      polygon(&p, points.map { [200 - $0[0], $0[1]] })
    }
    return p.applying(CGAffineTransform(scaleX: rect.width / 200, y: rect.height / 380))
  }
}

private func polygon(_ path: inout Path, _ points: [[Double]]) {
  guard let first = points.first else { return }
  path.move(to: CGPoint(x: first[0], y: first[1]))
  for point in points.dropFirst() { path.addLine(to: CGPoint(x: point[0], y: point[1])) }
  path.closeSubpath()
}
