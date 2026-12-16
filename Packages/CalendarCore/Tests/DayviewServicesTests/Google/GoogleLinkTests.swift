import Foundation
import Testing

@testable import DayviewServices

extension GoogleCalendarTests {
  @Test func titlesContainingMeetingInformationAreRedacted() {
    for title in [
      "Weekly https://zoom.us/j/123456789?pwd=secret", "guest@example.invalid",
      "Meet at meet.google.com/abc-defg-hij", "PIN 345", "Passcode ABC",
      "Call +1 (555) 123 4567", "pwd ABC", "   ",
    ] {
      #expect(GoogleLinks.summary(title) == nil)
    }
    #expect(GoogleLinks.summary("  Café\n東京   2026  ") == "Café 東京 2026")
  }

  @Test func meetingAndEventAllowLists() {
    for raw in [
      "https://meet.google.com/abc-defg-hij?authuser=0",
      "https://us02web.zoom.us/j/12345678901?pwd=X%2B4&from=web",
      "https://zoom.us:443/my/example",
      "https://ZOOM.US/j/123456789",
    ] {
      #expect(GoogleLinks.meeting(raw)?.absoluteString == raw)
      #expect(GoogleLinks.event(raw) == nil)
    }
    for raw in [
      "https://www.google.com/calendar/event?eid=abc",
      "https://calendar.google.com/calendar/u/1/r/eventedit/YWJj",
      "https://calendar.google.com/event?eid=abc%2Bdef",
    ] {
      #expect(GoogleLinks.event(raw)?.absoluteString == raw)
      #expect(GoogleLinks.meeting(raw) == nil)
    }
    for raw in [
      "http://meet.google.com/abc-defg-hij",
      "javascript:alert(1)",
      "zoommtg://zoom.us/j/123456789",
      "https://zoom.us.evil/j/123456789",
      "https://badzoom.us/j/123456789",
      "https://evil@zoom.us/j/123456789",
      "https://zoom.us:444/j/123456789",
      "https://zoom.us:443@evil.test/j/123456789",
      "https://zoom.us\\@evil.test/j/123456789",
      "https://zoom.us/j/123456789/../redirect",
      "https://zoom.us/j/123456789%2F..%2Fredirect",
      "https://zoom.us/redirect?to=https://example.invalid",
      "https://meet.google.com.evil.invalid/abc-defg-hij",
      "https://meet.google.com/redirect",
      "https://%6Deet.google.com/abc-defg-hij",
      "https://calendar.google.com.evil.invalid/calendar/event",
      "https://www.google.com/calendar-evil/event",
      "https://www.google.com/event",
      "https://www.google.com/calendar/../url?url=evil.invalid",
      "https://calendar.google.com/calendar/redirect",
      "https://meet.google.com/abc-defg-hij https://zoom.us/j/123456789",
    ] {
      #expect(GoogleLinks.meeting(raw) == nil)
      #expect(GoogleLinks.event(raw) == nil)
    }
  }

  @Test func conferencePriorityAndLocationSanitization() {
    let link = "https://meet.google.com/abc-defg-hij"
    let alternative = "https://zoom.us/j/123456789"
    #expect(
      GoogleLinks.conference(video: [], hangout: link, location: alternative)?.absoluteString
        == link)
    #expect(
      GoogleLinks.conference(video: [link, alternative], hangout: link, location: alternative)
        == nil)
    #expect(
      GoogleLinks.conference(video: [], hangout: nil, location: "  " + alternative)?.absoluteString
        == alternative)
    #expect(GoogleLinks.conference(video: [], hangout: nil, location: "Meet at " + link) == nil)
    #expect(GoogleLinks.location("Room 3") == "Room 3")
    #expect(GoogleLinks.location("東京 会議室") == "東京 会議室")
    for raw in [
      "user@example.invalid", "https://example.invalid", "dial 411", "Room 12345678",
      "+1 555 123 4567", "Passcode 321", "PIN ABC", "zoom.us", "pwd ABC", "abc\nxyz", "www example",
    ] {
      #expect(GoogleLinks.location(raw) == nil)
    }
  }
}
