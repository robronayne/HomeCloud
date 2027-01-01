module ApplicationHelper
  def preferences = @preferences ||= DisplayPreferences.read(cookies.signed[:display])

  def nav_link(text, path, pages)
    here = pages.match?(request.path)
    icon = { "Incidents" => :inbox, "Settings" => :settings, "History" => :history }.fetch(text)
    link_to safe_join([glyph(icon), tag.span(text)]), path, class: ("here" if here), "aria-current": ("page" if here)
  end

  def ago(time) = time_ago_in_words(time)

  def duration(seconds)
    return "#{seconds} s" if seconds < 90
    return "#{(seconds / 60.0).round} min" if seconds < 5400

    "#{(seconds / 3600.0).round(1)} h"
  end

  # One line over time, drawn here so that the page needs no library. The numbers are in data-points for
  # the finger or mouse that points at it
  def graph(line)
    values = line.points.map(&:last)
    low, high = values.minmax
    low, high = low - 1, high + 1 if low == high
    x = ->(time) { (300.0 * (time - line.from) / (line.to - line.from)).round(1) }
    y = ->(value) { (58 - 52.0 * (value - low) / (high - low)).round(1) }
    show = ->(value) { line.unit == :bytes ? number_to_human_size(value) : "#{number_with_precision(value, precision: line.digits, delimiter: ',')}#{line.unit}" }
    # Not joined where nothing answered
    parts = line.points.slice_when { |before, after| after.first - before.first > line.step * 2.5 }
    shapes = parts.map do |points|
      next tag.circle(cx: x[points[0][0]], cy: y[points[0][1]], r: 2) if points.one?

      tag.polyline(points: points.map { |time, value| "#{x[time]},#{y[value]}" }.join(" "))
    end
    shapes.unshift(tag.line(class: "mark", x1: x[line.mark], x2: x[line.mark], y1: 0, y2: 64)) if line.mark
    range = line.to - line.from
    format = range >= 86400 ? "%b %-d %H:%M" : (range < 120 ? "%H:%M:%S" : "%H:%M")
    clock = ->(time) { Time.zone.at(time).strftime(format) }
    tag.figure(class: "graph") do
      safe_join([
        tag.figcaption(safe_join([tag.span(line.name), tag.b(show[values.last]), tag.span("#{show[values.min]} to #{show[values.max]}")])),
        tag.svg(safe_join(shapes), viewBox: "0 0 300 64", preserveAspectRatio: "none", role: "img",
                "aria-label": "Now #{show[values.last]}, between #{show[values.min]} and #{show[values.max]}",
                data: { points: line.points.map { |time, value| [x[time], clock[time], show[value]] }.to_json }),
        tag.small(safe_join([tag.span(clock[line.from]), tag.output, (tag.span("Pressed at #{clock[line.mark]}") if line.mark), tag.span(clock[line.to])].compact))
      ])
    end
  end

  # Return the reason if the source of choices is unavailable.
  def options_of(param)
    param.options.call.map { |option| option.is_a?(Array) ? option : [option, option] }
  rescue Unavailable => error
    error.message
  end
end
