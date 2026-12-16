import AppIntents
import AppKit
import CalendarCore
import SwiftUI
import Testing
import WidgetKit

@testable import DayviewUI

private struct PanelDateIntent: AppIntent {
  static let title: LocalizedStringResource = "Select test date"
  @Parameter(title: "Day") var day: String
  init() {}
  @MainActor init(_ cell: DayCell) { day = cell.day?.rawValue ?? "overview" }
  func perform() async throws -> some IntentResult { .result() }
}

struct WidgetPanelTests {
  /// Medium has a calendar and agenda side by side. Large has a full-width
  /// schedule below the date, irrespective of a previous month-grid selection.
  @Test @MainActor
  func scheduleCardsStayWithinTheirFamilyBounds() throws {
    let calendar = Calendar.current
    let now = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 12, day: 15, hour: 21)))
    let day = CalendarDay(now)
    let interval = try #require(Interval.taskDay(day.rawValue))
    var snapshot = Snapshot.demo(at: now)
    snapshot.demo = false
    let tomorrow = try #require(
      calendar.date(from: DateComponents(year: 2026, month: 12, day: 16, hour: 18)))
    let nextDay = CalendarDay(tomorrow)
    snapshot.sources[0].rows = [
      ScheduleRow(
        id: UUID(), title: "Test task", color: "#ff0000", interval: interval, isTask: true),
      ScheduleRow(
        id: UUID(), eventID: UUID(), title: "Morning check-in", color: "#44aa55",
        interval: .timed(tomorrow, tomorrow.addingTimeInterval(1800))),
      ScheduleRow(
        id: UUID(), title: "Tomorrow task", color: "#ff0000",
        interval: try #require(Interval.taskDay(nextDay.rawValue)), isTask: true),
    ]

    for family in [WidgetFamily.systemMedium, .systemLarge] {
      for selection in [nil, day, nextDay] {
        let height: CGFloat = family == .systemMedium ? 164 : 344
        let view = ScheduleView(
          snapshot: snapshot, date: now, family: family, selectedDay: selection
        ) { cell in
          Button(intent: PanelDateIntent(cell)) { cell }
        }
        .padding(18)
        .frame(width: 344, height: height)
        .background(.black)
        .environment(\.colorScheme, .dark)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let bitmap = NSBitmapImageRep(cgImage: try #require(renderer.cgImage))
        var titleInk = [Int]()
        var actionInk = [Int]()
        var pixelsOutsideMargin = 0
        var firstCardY = Int.max
        var cardPixels = 0
        var meetingPixels = 0
        var misplaced = 0
        var headerPixels = 0
        for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
          for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
            guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
            if color.greenComponent > 0.5 {
              if x < 16 { pixelsOutsideMargin += 1 }
              if family == .systemMedium && y >= 18 && y < 45 {
                if (170..<235).contains(x) { titleInk.append(y) }
                if x >= 260 { actionInk.append(y) }
              }
            }
            let inAgenda = family == .systemMedium ? x >= 170 : y >= 90
            if color.greenComponent > 0.75 && color.redComponent < 0.65 && color.blueComponent < 0.7
            {
              if inAgenda { meetingPixels += 1 } else { misplaced += 1 }
            } else if color.redComponent > 0.8 && color.greenComponent < 0.7
              && color.blueComponent < 0.7
            {
              if inAgenda {
                cardPixels += 1
                firstCardY = min(firstCardY, y)
              } else {
                misplaced += 1
              }
            } else if !inAgenda && color.greenComponent > 0.5 {
              headerPixels += 1
            }
          }
        }
        #expect(pixelsOutsideMargin == 0)
        if family == .systemMedium {
          let titleBottom = try #require(titleInk.max())
          let actionBottom = try #require(actionInk.max())
          #expect(abs(titleBottom - actionBottom) <= 2)
        }
        if family == .systemLarge {
          #expect(firstCardY < 110)
        }
        #expect(headerPixels > 75)
        #expect(cardPixels > 200)
        if family == .systemMedium && selection == day {
          #expect(meetingPixels == 0)
        } else {
          #expect(meetingPixels > 200)
        }
        #expect(misplaced == 0)
      }
    }
  }
}
