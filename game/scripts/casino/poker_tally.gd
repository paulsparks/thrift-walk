class_name PokerTally
extends RefCounted
## What each account's poker has come to today, so that winnings count
## towards a player's lifetime total only as far as they take that past its
## best so far (PokerGame). Chips passed back and forth between friends, hand
## after hand or sitting after sitting, therefore count once at most.
##
## A day is a date in US Eastern time, the day the backend counts winnings
## by. The count is kept in memory: it starts again when the game server does.
##
## Every call takes `open`: account -> the tokens open on the backend for its
## chips at the table now. When the day turns, those count as bought on the
## new day, so that being paid for them is not counted as winning them.

## The day being counted (YYYY-MM-DD), or "" before anything has been.
var day := ""
# Tokens paid to each account less tokens taken from it today, and the most
# that has come to, which is what has counted towards its lifetime total.
var _net: Dictionary[String, int] = {}
var _best: Dictionary[String, int] = {}


## Counts `amount` tokens a player paid for chips.
func spent(user_id: String, amount: int, open: Dictionary[String, int]) -> void:
	roll(open)
	_net[user_id] = (_net.get(user_id, 0) as int) - amount


## Counts `paid` tokens about to be paid to a player for their chips, and
## returns how many of them count as earned.
func earned(user_id: String, paid: int, open: Dictionary[String, int]) -> int:
	roll(open)
	var net := (_net.get(user_id, 0) as int) + paid
	_net[user_id] = net
	var best := _best.get(user_id, 0) as int
	if net <= best:
		return 0
	_best[user_id] = net
	return net - best


## Takes back what `earned` counted on `on_day` for a payment that was
## refused.
func unpay(user_id: String, paid: int, counted: int, on_day: String) -> void:
	if on_day != day:
		return
	_net[user_id] = (_net.get(user_id, 0) as int) - paid
	_best[user_id] = (_best.get(user_id, 0) as int) - counted


## Starts a new day's count once the day has turned.
func roll(open: Dictionary[String, int], now: int = int(Time.get_unix_time_from_system())) -> void:
	var today := eastern_date(now)
	if today == day:
		return
	day = today
	_net.clear()
	_best.clear()
	for user_id: String in open:
		_net[user_id] = -open[user_id]


## The date (YYYY-MM-DD) in US Eastern time at `unix` seconds. Daylight
## saving time runs from 2:00 on the second Sunday in March to 2:00 on the
## first Sunday in November.
static func eastern_date(unix: int) -> String:
	var year := Time.get_datetime_dict_from_unix_time(unix).year as int
	var summer_from := _sunday(year, 3, 2) + 7 * 3600
	var summer_to := _sunday(year, 11, 1) + 6 * 3600
	var hours := 4 if unix >= summer_from and unix < summer_to else 5
	return Time.get_date_string_from_unix_time(unix - hours * 3600)


## Midnight UTC on the `nth` Sunday of `month` in `year`, in unix seconds.
static func _sunday(year: int, month: int, nth: int) -> int:
	var first := Time.get_unix_time_from_datetime_dict(
		{"year": year, "month": month, "day": 1, "hour": 0, "minute": 0, "second": 0}
	)
	var weekday := Time.get_datetime_dict_from_unix_time(first).weekday as int
	return first + ((7 - weekday) % 7 + 7 * (nth - 1)) * 86400
