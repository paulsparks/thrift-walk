extends Node3D
## No backend or GPU needed: checks that the lobby's arcade screens show what is
## on display in the stalls (ArcadeRow), and drawings where nothing is.
const MALL := preload("res://scenes/maps/retro_mall.tscn")
var _failed := false


func _ready() -> void:
	# (Market empties itself when the scene changes; let that pass first.)
	await get_tree().process_frame
	Market.set_process(false)
	Market.placements.clear()
	var mall := MALL.instantiate() as Node3D
	add_child(mall)
	var row := mall.get_node("Lobby/Arcades") as ArcadeRow
	_check_screens(row)
	await _check_items(row)
	await _check_edits(row)
	mall.free()
	Market.clear()
	print("ARCADE_SMOKE_PASS" if not _failed else "ARCADE_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("ARCADE_SMOKE_FAIL: " + description)


## Three cabinets, each with a game of its own, all with something to show.
func _check_screens(row: ArcadeRow) -> void:
	var games: Dictionary[int, bool] = {}
	for cabinet in row.get_children():
		if not cabinet.has_node("Screen"):
			continue
		var screen := cabinet.get_node("Screen") as MeshInstance3D
		var material := screen.get_active_material(0) as ShaderMaterial
		games[material.get_shader_parameter("game") as int] = true
		var pictures := material.get_shader_parameter("pictures") as Texture2DArray
		check(
			pictures != null and pictures.get_layers() == ArcadeRow.PICTURES,
			"%s has the row's pictures" % cabinet.name
		)
	check(games.size() == ArcadeRow.TITLES.size(), "every cabinet has its own game")
	for slot in ArcadeRow.PICTURES:
		check(row.shown(slot).is_empty(), "drawings while nothing is on display")


func _check_items(row: ArcadeRow) -> void:
	# Pictures that are here already, so that nothing is downloaded.
	for index in 4:
		_display("item-%d" % index, "scan-%d" % index)
	# A second one of the same thing.
	_display("twin", "scan-0")
	row.refill()
	await get_tree().process_frame
	check(_shown(row).size() == 4, "every item on display once, a double left out")
	var some := _shown(row)[0]
	Market.placements.erase(some)
	if some == "item-0" or some == "twin":
		Market.placements.erase("item-0")
		Market.placements.erase("twin")
	row.refill()
	await get_tree().process_frame
	check(not _shown(row).has(some), "an item taken off display goes")
	check(_shown(row).size() == 3, "the others stay")
	Market.placements.clear()
	row.refill()
	check(_shown(row).is_empty(), "drawings again once all are gone")


## What a seller changes shows, and no two places wait for the same picture.
func _check_edits(row: ArcadeRow) -> void:
	for index in ArcadeRow.PICTURES:
		_display("new-%d" % index, "new-scan-%d" % index)
	row.refill()
	await get_tree().process_frame
	check(_shown(row).size() == ArcadeRow.PICTURES, "as many items as places fill them all")
	# (The world is a new one after every change, as from the backend.)
	Market.placements["new-0"] = (Market.placements["new-0"] as Dictionary).duplicate()
	Market.placements["new-0"]["name"] = "Renamed"
	_display("new-1", "other-scan")
	row.refill()
	await get_tree().process_frame
	check(_shown(row).size() == ArcadeRow.PICTURES, "all places are still filled")
	for slot in ArcadeRow.PICTURES:
		var item := row.shown(slot)
		check(item == (Market.placements[str(item.id)] as Dictionary), "the item as it is now")
	# With downloads that take a while, no two places may pick the same.
	Market.placements.clear()
	row.refill()
	for index in ArcadeRow.PICTURES:
		_display("slow-%d" % index, "slow-scan-%d" % index)
		Market._textures.erase("slow-scan-%d:scan:thumb:small" % index)
	row.refill()
	var coming: Dictionary[String, bool] = {}
	for id in row._coming:
		coming[id] = true
	check(coming.size() == ArcadeRow.PICTURES and not coming.has(""), "each waits for its own")


func _display(id: String, scan: String) -> void:
	Market.placements[id] = {
		"id": id, "name": "A thing", "surfaceId": "stall-2-table-left", "scanJobId": scan
	}
	var image := Image.create(8, 8, false, Image.FORMAT_RGBA8)
	Market._textures[scan + ":scan:thumb:small"] = ImageTexture.create_from_image(image)


func _shown(row: ArcadeRow) -> Array[String]:
	var ids: Array[String] = []
	for slot in ArcadeRow.PICTURES:
		if not row.shown(slot).is_empty():
			ids.append(str(row.shown(slot).id))
	return ids
