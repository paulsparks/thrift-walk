extends Node3D
## No backend or GPU needed: checks the retro mall map against the rules the
## game and the web API share (stall count, surface ids, who may place where).
const MALL := preload("res://scenes/maps/retro_mall.tscn")
const VALIDATION := "../web/src/lib/market/validation.ts"
const SIDES: Array[String] = ["left", "back", "right"]
# The player's camera is this far above the floor.
const EYE := 2.2
var _failed := false


func _ready() -> void:
	Market.set_process(false)
	Market.placements.clear()
	Market.stalls.clear()
	# The mall has to be the running scene, as it is in the game, for the server
	# and market scripts to find it.
	await get_tree().process_frame
	var mall := MALL.instantiate() as Node3D
	get_tree().root.add_child(mall)
	get_tree().current_scene = mall
	await get_tree().physics_frame
	await get_tree().physics_frame
	var stalls := _stalls()
	check(Server.current_world() == mall, "server recognises the map")
	check(stalls.size() == 10, "ten stalls")
	_check_shared_constants(stalls.size())
	_check_surfaces(stalls)
	_check_access(stalls)
	_check_spawns()
	_check_signs(stalls)
	_check_placement_rules()
	_check_snapshots()
	_check_panel()
	print("STALL_SMOKE_PASS" if not _failed else "STALL_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


## Stalls by number.
func _stalls() -> Dictionary[int, Stall]:
	var found: Dictionary[int, Stall] = {}
	for node: Node in get_tree().get_nodes_in_group("stall"):
		var stall := node as Stall
		check(not found.has(stall.number), "stall number %d used once" % stall.number)
		found[stall.number] = stall
	for number in range(1, found.size() + 1):
		check(found.has(number), "stall %d exists" % number)
	return found


## The numbers that have to be kept the same by hand in the game and the web app.
func _check_shared_constants(stall_count: int) -> void:
	var path := ProjectSettings.globalize_path("res://").path_join(VALIDATION)
	if not FileAccess.file_exists(path):
		print("skipped: web sources not next to the game project")
		return
	var source := FileAccess.get_file_as_string(path)
	check(_constant(source, "STALL_COUNT") == str(stall_count), "STALL_COUNT matches the map")
	check(_constant(source, "GAME_PROTOCOL") == str(Api.PROTOCOL), "protocol versions match")
	check(_constant(source, "WORLD_ID") == '"%s"' % Server.WORLD_ID, "world ids match")


func _constant(source: String, constant: String) -> String:
	var pattern := RegEx.create_from_string("export const %s = ([^;]+);" % constant)
	var found := pattern.search(source)
	return found.get_string(1) if found else ""


func _check_surfaces(stalls: Dictionary[int, Stall]) -> void:
	var expected: Dictionary[String, String] = {}
	for number: int in stalls:
		for side in SIDES:
			expected["stall-%d-table-%s" % [number, side]] = "table"
			expected["stall-%d-wall-%s" % [number, side]] = "wall"
	var seen: Dictionary[String, bool] = {}
	for node: Node in get_tree().get_nodes_in_group("display_surface"):
		var id := str(node.get_meta("surface_id", ""))
		check(expected.has(id), "known surface id: '%s'" % id)
		check(not seen.has(id), "surface id used once: " + id)
		seen[id] = true
		check(Market.surface_kind(node) == str(expected.get(id, "")), "surface kind: " + id)
		check(id.begins_with(Market.surface_stall(node) + "-"), "surface names its stall: " + id)
		check(Market.find_surface(id) == node, "surface found by id: " + id)
	check(seen.size() == expected.size(), "six surfaces per stall")


## Every stall can be walked into, and every surface used from where a player
## would stand, with the real walls, tables and signs in the way.
func _check_access(stalls: Dictionary[int, Stall]) -> void:
	var space := get_world_3d().direct_space_state
	check(_clear(space, Vector3(2, 1.0, -6), Vector3(2, 1.0, -11)), "lobby opens to concourse")
	for number: int in stalls:
		var stall := stalls[number]
		var xf := stall.global_transform
		for height: float in [0.3, 1.2, EYE + 0.2]:
			check(
				_clear(space, xf * Vector3(0, height, 1.2), xf * Vector3(0, height, -3.0)),
				"stall %d entrance is open at %.1f m" % [number, height]
			)
		for side in SIDES:
			var table := stall.get_node("Tables/" + side.capitalize()) as Node3D
			var table_id := "%s-table-%s" % [stall.stall_id, side]
			# A scan placed unturned shows its front (+Z) the way its table
			# faces, which must be into the stall, where shoppers stand.
			var inside := xf * Vector3(0, 0, -3.0) - table.global_position
			check(
				inside.dot(Market.surface_transform(table).basis.z) > 1.0,
				"%s faces into the stall" % table_id
			)
			var eye := Market.surface_transform(table) * Vector3(0, EYE, 1.0)
			var reason := Market.validate_position(Vector3(0, 0.9, 0), eye, null, true, table_id)
			check(reason.is_empty(), "%s usable: %s" % [table_id, reason])
			# The far corner must be reachable from somewhere along the table's front.
			eye = Market.surface_transform(table) * Vector3(1.2, EYE, 1.0)
			reason = Market.validate_position(Vector3(1.5, 0.9, -0.4), eye, null, true, table_id)
			check(reason.is_empty(), "%s far corner usable: %s" % [table_id, reason])
			var board := stall.get_node("Boards/" + side.capitalize()) as Node3D
			var wall_id := "%s-wall-%s" % [stall.stall_id, side]
			var board_xf := Market.surface_transform(board)
			# Standing against the table in front of the board.
			eye = board_xf * Vector3(0, EYE - board.position.y, 1.8)
			for slot: Vector3 in [
				Vector3(0, 0, 0.06), Vector3(0, 1.1, 0.06), Vector3(0, -1.1, 0.06)
			]:
				reason = Market.validate_position(slot, eye, null, true, wall_id)
				check(reason.is_empty(), "%s slot %s usable: %s" % [wall_id, slot, reason])
			eye = board_xf * Vector3(2.0, EYE - board.position.y, 1.8)
			reason = Market.validate_position(Vector3(2.7, 1.1, 0.06), eye, null, true, wall_id)
			check(reason.is_empty(), "%s corner usable: %s" % [wall_id, reason])
		# The sign is read and used from the concourse.
		var sign_xf := stall.sign_body.global_transform
		var stand := sign_xf * Vector3(0, EYE, 1.5)
		var query := PhysicsRayQueryParameters3D.create(stand, sign_xf * Vector3(0, 1.2, 0), 3)
		var hit := space.intersect_ray(query)
		check(
			(hit.get("collider") as Node) == stall.sign_body,
			"stall %d sign can be aimed at" % number
		)
		check(stand.distance_to(sign_xf.origin) < PlayerView.REACH_DISTANCE, "sign within reach")
		check(absf(stand.x) < 4.5, "stall %d sign faces the concourse" % number)


func _clear(space: PhysicsDirectSpaceState3D, from: Vector3, to: Vector3) -> bool:
	return space.intersect_ray(PhysicsRayQueryParameters3D.create(from, to, 1)).is_empty()


func _check_spawns() -> void:
	var space := get_world_3d().direct_space_state
	var points: Array[Vector3] = []
	for node: Node in get_tree().get_nodes_in_group("spawn_point"):
		points.append((node as Node3D).global_position)
	check(points.size() == 10, "ten spawn points")
	var body := SphereShape3D.new()
	body.radius = 0.45
	for index in points.size():
		var point := points[index]
		var floor_query := PhysicsRayQueryParameters3D.create(point, point + Vector3.DOWN * 2, 1)
		var ground := space.intersect_ray(floor_query)
		check(
			not ground.is_empty() and absf((ground.position as Vector3).y) < 0.05,
			"spawn %d is over the floor" % index
		)
		var shape_query := PhysicsShapeQueryParameters3D.new()
		shape_query.shape = body
		shape_query.transform = Transform3D(Basis.IDENTITY, point)
		check(space.intersect_shape(shape_query, 1).is_empty(), "spawn %d is unobstructed" % index)
		check(
			point.z > 0.0 and point.z < 10.0 and absf(point.x) < 11.0, "spawn %d in lobby" % index
		)
		for other in range(index + 1, points.size()):
			check(
				point.distance_to(points[other]) >= Server.SPAWN_CLEARANCE,
				"spawns %d and %d are apart" % [index, other]
			)


func _check_signs(stalls: Dictionary[int, Stall]) -> void:
	var free := stalls[2]
	var taken := stalls[3]
	var own := stalls[4]
	Market.stalls = {
		"stall-3": {"stallId": "stall-3", "storeName": "Vinyl Vault", "mine": false},
		"stall-4":
		{
			"stallId": "stall-4",
			"storeName": "A store with a very long name indeed, far too long",
			"mine": true,
			"storeId": "store-a"
		},
	}
	Market.refreshed.emit()
	check(_text(free, "StoreName") == "AVAILABLE", "free stall is marked available")
	check(_tooltip(free) == "Claim stall 2", "free stall offers a claim")
	check(_text(free, "Sign/Title") == "STALL 02", "sign shows its number")
	check(_text(free, "Number") == "02", "fascia shows its number")
	check(_text(taken, "StoreName") == "Vinyl Vault", "claimed stall shows the store name")
	check(_text(taken, "Sign/Status") == "Vinyl Vault", "sign shows the store name")
	check(_tooltip(taken) == "Stall 3 · Vinyl Vault", "claimed stall tooltip")
	check(_text(own, "Sign/Status") == "Your stall", "own stall is labelled")
	check(_tooltip(own) == "Manage your stall", "own stall offers management")
	var long_name := own.get_node("StoreName") as Label3D
	check(long_name.text.length() <= Stall.NAME_LIMIT, "long store names are clipped")
	check(long_name.font_size < Stall.NAME_FONT_SIZE, "long store names shrink to fit")
	check(str(Market.my_stall().get("stallId", "")) == "stall-4", "own stall is found")
	Market.stalls.clear()
	Market.refreshed.emit()
	check(_text(taken, "StoreName") == "AVAILABLE", "released stall is available again")
	check(Market.my_stall().is_empty(), "no stall after release")


func _text(stall: Stall, path: String) -> String:
	return (stall.get_node(path) as Label3D).text


func _tooltip(stall: Stall) -> String:
	return (stall.get_node("Sign/InteractComponent") as InteractComponent).tooltip


func _check_placement_rules() -> void:
	var own_table := Market.find_surface("stall-4-table-back")
	var other_wall := Market.find_surface("stall-5-wall-left")
	Market.set("_item", {"id": "item", "storeId": "store-a"})
	check(
		Market._stall_problem(own_table) == "Claim a stall before placing items",
		"placing needs a stall"
	)
	Market.stalls = {
		"stall-4": {"stallId": "stall-4", "storeName": "A", "mine": true, "storeId": "store-a"},
		"stall-5": {"stallId": "stall-5", "storeName": "B", "mine": false, "storeId": null},
	}
	check(Market._stall_problem(own_table).is_empty(), "own stall accepts its store's items")
	check(
		Market._stall_problem(other_wall) == "Place items in your own stall",
		"another player's stall is refused"
	)
	check(
		Market._stall_problem(Market.find_surface("stall-6-table-left")).contains("own stall"),
		"an unclaimed stall is refused too"
	)
	Market.set("_item", {"id": "item", "storeId": "store-b"})
	check(
		Market._stall_problem(own_table) == "Your stall is showing a different store",
		"items from another store are refused"
	)
	check(
		Market.surface_stall(Market._nearest_own_surface("table", Vector3(0, 0, 8))) == "stall-4",
		"placement guides to the player's own stall"
	)
	Market.set("_item", {})
	Market.stalls.clear()


## A player's view of the world (GET /api/market/world) names their own stall.
func _check_snapshots() -> void:
	var data := {
		"revision": 7,
		"placements": [],
		"stalls":
		[
			{"stallId": "stall-1", "storeName": "A", "mine": true, "storeId": "store-a"},
			{"stallId": "stall-2", "storeName": "B", "mine": false, "storeId": null},
		]
	}
	check(Market.apply_snapshot(data), "a player's snapshot applies")
	check(str(Market.my_stall().get("storeId", "")) == "store-a", "claim read from snapshot")
	check(Market.stalls.size() == 2, "every claim is kept")
	check(not Market.apply_snapshot(data), "the same revision again changes nothing")
	data.revision = 5
	data.stalls = []
	check(not Market.apply_snapshot(data), "an older fetch's snapshot changes nothing")
	check(Market.apply_snapshot(data, true), "but the newest one does, though its count is lower")
	check(Market.revision == 5 and Market.stalls.is_empty(), "the backend's count went back")
	Market.clear()


## The claim panel has to know the player's stores before it says they have none.
func _check_panel() -> void:
	var panel := StallPanel.new()
	var base_url := Api.base_url
	# Refused before anything is sent, so the store list fails to load at once.
	Api.base_url = "http://stores.invalid"
	Market.stalls = {
		"stall-4": {"stallId": "stall-4", "storeName": "Mine", "mine": true, "storeId": "store-a"}
	}
	panel.open("stall-4")
	check(_panel_says("This is your stall"), "own stall opens")
	check(not panel._stores_failed, "own stall does not ask for the store list")
	# The player gives it up while its sign is still open.
	Market.stalls.clear()
	panel.world_refreshed()
	check(panel._stores_failed, "a stall freed while its sign is open asks for the store list")
	check(not _panel_says("You need a store"), "an unknown store list is not taken for no store")
	check(_panel_says("could not be loaded"), "a failed store list says so")
	panel.world_refreshed()
	check(_panel_says("could not be loaded"), "a failed store list is not asked for in a loop")
	panel._stores_known = true
	panel._stores_failed = false
	panel.world_refreshed()
	check(_panel_says("You need a store"), "a loaded, empty store list means no store")
	panel._stores = [{"id": "store-a", "name": "Vinyl Vault"}]
	panel.world_refreshed()
	check(_panel_says("Choose which of your stores"), "a loaded store can be chosen")
	panel.open("stall-2")
	check(panel._stores_failed, "opening a free stall asks for the store list again")
	Api.base_url = base_url
	InputMode.set_mode(InputMode.Mode.PLAYING)


func _panel_says(text: String) -> bool:
	for node: Node in (AppUI.get("_box") as Node).find_children("*", "Label", true, false):
		if text in (node as Label).text:
			return true
	return false


func check(ok: bool, description: String) -> void:
	if not ok:
		_failed = true
		push_error("STALL_SMOKE_FAIL: " + description)
