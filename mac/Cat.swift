// The cat in the sidebar. It says something else on every page and only moves while you look at the app.
import SwiftUI

struct CatView: View {
    let page: Page, moving: Bool, happy: Bool

    var body: some View {
        HStack(alignment: .top, spacing: 4) {
            TimelineView(.animation(minimumInterval: 1 / 20, paused: !moving)) { time in
                Canvas { canvas, _ in Self.draw(&canvas, moving ? time.date.timeIntervalSinceReferenceDate : 0.5, page, happy) }
            }
            .frame(width: 74, height: 62)
            Text(L.t(happy ? "Purr!" : page.catSays)).font(.system(size: 11)).padding(.horizontal, 8).padding(.vertical, 4)
                .background(Look.raised, in: RoundedRectangle(cornerRadius: 9)).fixedSize()
            Spacer(minLength: 0)
        }
        .frame(height: 62)
        .accessibilityElement().accessibilityLabel(L.t("Cat"))
    }

    static func draw(_ c: inout GraphicsContext, _ t: Double, _ page: Page, _ happy: Bool) {
        let fur = GraphicsContext.Shading.color(Look.accent), stripe = GraphicsContext.Shading.color(Color(red: 0.85, green: 0.42, blue: 0.16))
        let cream = GraphicsContext.Shading.color(Color(red: 1, green: 0.93, blue: 0.86)), dark = GraphicsContext.Shading.color(Color(red: 0.13, green: 0.1, blue: 0.09))
        let line = StrokeStyle(lineWidth: 1.6, lineCap: .round), asleep = page == .startup && !happy
        let breath = sin(t * 1.8) * 0.6, sway = sin(t * (happy ? 6 : 2)) * 5

        var tail = Path()
        tail.move(to: CGPoint(x: 18, y: 56))
        tail.addCurve(to: CGPoint(x: 6 + sway, y: 30), control1: CGPoint(x: 0, y: 58), control2: CGPoint(x: 2, y: 42))
        c.stroke(tail, with: fur, style: StrokeStyle(lineWidth: 6, lineCap: .round))

        c.fill(Path(ellipseIn: CGRect(x: 13, y: 31 - breath, width: 34, height: 30 + breath)), with: fur)
        c.fill(Path(ellipseIn: CGRect(x: 23, y: 39, width: 16, height: 21)), with: cream)
        for x in [17.0, 33.0] { c.fill(Path(ellipseIn: CGRect(x: x, y: 55, width: 12, height: 7)), with: fur) }

        // One paw works along on the pages where something happens.
        if !asleep {
            let lift = page == .overview || happy ? sin(t * 5) * 4 - 10 : page == .clean || page == .tweaks ? sin(t * 7) * 3 : 0
            var arm = Path()
            arm.move(to: CGPoint(x: 42, y: 44))
            arm.addLine(to: CGPoint(x: 52 + sin(t * 5) * 2, y: 48 + lift))
            c.stroke(arm, with: fur, style: StrokeStyle(lineWidth: 7, lineCap: .round))
        }

        c.translateBy(x: 0, y: (asleep ? 8 : 0) - breath)
        for (a, b, d) in [((15.0, 18.0), (17.0, 2.0), (28.0, 10.0)), ((47.0, 18.0), (45.0, 2.0), (34.0, 10.0))] {
            var ear = Path()
            ear.move(to: CGPoint(x: a.0, y: a.1)); ear.addLine(to: CGPoint(x: b.0, y: b.1)); ear.addLine(to: CGPoint(x: d.0, y: d.1)); ear.closeSubpath()
            c.fill(ear, with: fur)
        }
        c.fill(Path(ellipseIn: CGRect(x: 13, y: 8, width: 36, height: 28)), with: fur)
        c.fill(Path(ellipseIn: CGRect(x: 23, y: 23, width: 16, height: 11)), with: cream)
        for x in [27.0, 31.0, 35.0] {
            var s = Path(); s.move(to: CGPoint(x: x, y: 10)); s.addLine(to: CGPoint(x: x, y: 15)); c.stroke(s, with: stripe, style: line)
        }
        let blink = t.truncatingRemainder(dividingBy: 4) > 3.85
        for x in [23.0, 39.0] {
            if asleep || happy || blink {
                var lid = Path(); lid.move(to: CGPoint(x: x - 3, y: 21)); lid.addQuadCurve(to: CGPoint(x: x + 3, y: 21), control: CGPoint(x: x, y: happy ? 17 : 24)); c.stroke(lid, with: dark, style: line)
            } else {
                c.fill(Path(ellipseIn: CGRect(x: x - 2.6, y: 17, width: 5.2, height: 7)), with: dark)
                c.fill(Path(ellipseIn: CGRect(x: x - 0.4, y: 18, width: 2, height: 2)), with: .color(.white))
            }
        }
        var nose = Path(); nose.move(to: CGPoint(x: 29, y: 25)); nose.addLine(to: CGPoint(x: 33, y: 25)); nose.addLine(to: CGPoint(x: 31, y: 27.5)); nose.closeSubpath()
        c.fill(nose, with: dark)
        var mouth = Path(); mouth.move(to: CGPoint(x: 27, y: 29)); mouth.addQuadCurve(to: CGPoint(x: 31, y: 28), control: CGPoint(x: 29, y: 31)); mouth.addQuadCurve(to: CGPoint(x: 35, y: 29), control: CGPoint(x: 33, y: 31))
        c.stroke(mouth, with: dark, style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
    }
}
