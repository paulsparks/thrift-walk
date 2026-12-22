class_name CasinoRng
extends RefCounted
## The casino's dice. Every number comes from the operating system's
## cryptographic random source (through Godot's Crypto class), on the game
## server only, so nobody can predict or steer a result: not a player, and not
## someone who has watched every earlier spin.

static var _crypto := Crypto.new()


## A whole number from 0 to `count` - 1, each exactly as likely as the others.
static func below(count: int) -> int:
	assert(count >= 1 and count <= 0x10000, "count out of range")
	# Four random bytes make a number from 0 to 2^32 - 1. Taking that modulo
	# `count` would favour the low results slightly, so numbers above the last
	# whole multiple of `count` are thrown away and drawn again.
	var limit := 0x100000000 - (0x100000000 % count)
	while true:
		var value := _crypto.generate_random_bytes(4).decode_u32(0)
		if value < limit:
			return value % count
	return 0
