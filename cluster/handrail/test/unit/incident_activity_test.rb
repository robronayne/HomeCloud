require_relative "../test_helper"

class IncidentActivityTest < ActiveSupport::TestCase
  test "sample one day of concurrency including snoozes and exclude closed alerts at the endpoint" do
    now = Time.current
    rows = [[now - 26.hours, now - 22.hours], [now - 2.hours, now - 1.hour]]
    replace(Database, :try) { rows }
    values = IncidentActivity.series([alert("PiHot", starts_at: now - 90.minutes, state: "suppressed")], now:)
    assert_equal 25, values.length
    assert_equal [1, 1, 0], values.first(3)
    assert_equal [2, 1, 1], values.last(3)
  end

  test "incidents between two full hours count in the peak" do
    now = Time.current
    rows = [[now - 50.minutes, now - 40.minutes], [now - 45.minutes, now - 30.minutes], [now - 20.minutes, now - 10.minutes],
            [now - 290.minutes, now - 280.minutes]]
    replace(Database, :try) { rows }
    values = IncidentActivity.series([], now:)
    assert_equal [1, 0, 0, 0, 2, 0], values.last(6)
  end
end
