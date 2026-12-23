@tool
extends RefCounted
## Dates and times the way the Checkpoints tab says them.

const WingmanSession := preload("../session/wingman_session.gd")

const MONTHS := ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
const SECONDS_PER_DAY := 24 * 60 * 60


## "2026-12-22"
static func get_day(unix_time: float) -> String:
	return WingmanSession.format_time(unix_time).get_slice(" ", 0)


## "14:20"
static func get_clock_time(unix_time: float) -> String:
	return WingmanSession.format_time(unix_time).get_slice(" ", 1).left(5)


## "Today", "Yesterday", "20 Dec", or "20 Dec 2025" in another year, from "2026-12-20".
static func describe_day(day: String) -> String:
	var now := Time.get_unix_time_from_system()
	if day == get_day(now):
		return "Today"
	if day == get_day(now - SECONDS_PER_DAY):
		return "Yesterday"
	var description := "%d %s" % [int(day.get_slice("-", 2)), MONTHS[clampi(int(day.get_slice("-", 1)) - 1, 0, 11)]]
	return description if day.left(4) == get_day(now).left(4) else "%s %s" % [description, day.left(4)]


## "14:20" today, "Yesterday 14:20" or "20 Dec 14:20" before.
static func describe_time(unix_time: float) -> String:
	var day := describe_day(get_day(unix_time))
	return get_clock_time(unix_time) if day == "Today" else "%s %s" % [day, get_clock_time(unix_time)]
