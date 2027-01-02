require_relative "../test_helper"

class IncidentActivityTest < ActiveSupport::TestCase
  test "each alert counts once, in the hour in which it was triggered" do
    now = Time.current
    rows = [["a", now - 23.5.hours], ["b", now - 90.minutes], ["c", now - 70.minutes], ["c", now - 10.minutes]]
    replace(Database, :try) { rows }
    current = [alert("PiHot", fingerprint: "c", starts_at: now - 10.minutes), alert("PiDown", fingerprint: "d", starts_at: now - 1.minute),
               alert("PiDown", fingerprint: "e", starts_at: now - 2.days)]
    values = IncidentActivity.series(current, now:)
    assert_equal 24, values.size
    assert_equal [1, 0], values.first(2)
    assert_equal [0, 2, 2], values.last(3)
    assert_equal 5, values.sum
  end

  test "there is no chart without the database" do
    replace(Database, :try) { nil }
    assert_nil IncidentActivity.series([])
  end
end
