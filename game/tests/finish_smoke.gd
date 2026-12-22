extends Node3D
## No backend or GPU needed: checks that the mall's floors, walls and ceilings
## get their finish (MallFinish), that the baked maps cover the building, and
## that the places the shaders have in their uniforms are the real ones: the
## rooms the floor mirrors, and the neon the casino's walls glow round.
const MALL := preload("res://scenes/maps/retro_mall.tscn")
const TILE := preload("res://resources/shaders/mall/tile.gdshader")
const WALL := preload("res://resources/shaders/mall/wall.gdshader")
const CARPET := preload("res://resources/shaders/mall/casino_carpet.gdshader")
const BULBS := preload("res://resources/shaders/bulbs.gdshader")
var _failed := false


func _ready() -> void:
	Market.set_process(false)
	var mall := MALL.instantiate() as Node3D
	add_child(mall)
	_check_finished(mall)
	_check_maps(mall)
	_check_rooms(mall)
	_check_casino(mall)
	mall.queue_free()
	print("FINISH_SMOKE_PASS" if not _failed else "FINISH_SMOKE_FAIL")
	get_tree().quit(1 if _failed else 0)


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("FINISH_SMOKE_FAIL: " + description)


## Every kind of surface is finished, and none is left plain.
func _check_finished(mall: Node3D) -> void:
	var seen: Dictionary[Shader, bool] = {}
	for node: Node in mall.find_children("*", "MeshInstance3D", true, false):
		var model := node as MeshInstance3D
		if model.mesh == null or not model.is_visible_in_tree():
			continue
		for surface in model.mesh.get_surface_count():
			var material := model.get_active_material(surface)
			if material is ShaderMaterial:
				seen[(material as ShaderMaterial).shader] = true
			elif material is StandardMaterial3D:
				var texture := (material as StandardMaterial3D).albedo_texture
				var path := texture.resource_path if texture != null else ""
				check(not MallFinish.SHADERS.has(path), "%s is left plain" % model.name)
	for path: String in MallFinish.SHADERS:
		check(seen.has(MallFinish.SHADERS[path]), "something is finished for " + path)
	check(seen.has(BULBS), "the casino's light bulbs run")


## The baked maps have the shape of the area they stand for, and the building
## lies inside it.
func _check_maps(mall: Node3D) -> void:
	for map: Texture2D in [MallFinish.OCCLUSION, MallFinish.GLOW]:
		var scale := map.get_size() / MallFinish.MAP.size
		check(absf(scale.x / scale.y - 1.0) < 0.01, "%s is not stretched" % map.resource_path)
		check(scale.x > 4.0, "%s has been baked" % map.resource_path)
	for shell: String in ["Shell", "CasinoShell"]:
		for node: Node in mall.get_node(shell).find_children("*", "MeshInstance3D", true, false):
			var model := node as MeshInstance3D
			var box := model.global_transform * model.get_aabb()
			var area := Rect2(box.position.x, box.position.z, box.size.x, box.size.z)
			# (The outer faces of the walls, which nobody sees, may stick out.)
			check(MallFinish.MAP.grow(0.25).encloses(area), "%s is on the maps" % model.name)


## The walls the floor mirrors stand where the map's walls do. Measured on the
## collision shapes, which need no physics step.
func _check_rooms(mall: Node3D) -> void:
	# Inner faces of the lobby's side and front walls, and the concourse's end.
	var lobby_half := INF
	var front := INF
	var end := -INF
	for node: Node in mall.get_node("ShellBody").get_children():
		var shape := node as CollisionShape3D
		var box := shape.shape as BoxShape3D
		if box == null or box.size.y < 2.0:
			continue
		var low := shape.position - box.size / 2.0
		var high := shape.position + box.size / 2.0
		if box.size.x < 0.5 and shape.position.x > 0.0:
			lobby_half = low.x
		elif box.size.z < 0.5 and shape.position.z > 0.0:
			front = low.z
		elif box.size.z < 0.5 and shape.position.z < -20.0:
			end = high.z
	_check_uniform(TILE, "lobby_half", [lobby_half])
	_check_uniform(TILE, "lobby_front", [front])
	_check_uniform(TILE, "concourse_end", [end])
	var stall := mall.get_node("Stalls/Stall2") as Node3D
	_check_uniform(TILE, "concourse_half", [stall.position.x])


## The casino's walls, and the card suits: one above each slot machine.
func _check_casino(mall: Node3D) -> void:
	var half := INF
	var start := INF
	var end := INF
	for node: Node in mall.get_node("CasinoBody").get_children():
		var shape := node as CollisionShape3D
		var box := shape.shape as BoxShape3D
		# Only the walls: the doors standing open are shapes here too.
		if box == null or maxf(box.size.x, box.size.z) < 5.0 or box.size.y < 2.0:
			continue
		var low := shape.position - box.size / 2.0
		if box.size.x < 0.5 and shape.position.x > 0.0:
			half = low.x
			start = low.z
		elif box.size.z < 0.5 and shape.position.z > 20.0:
			end = low.z
	_check_uniform(WALL, "casino_walls", [half, end])
	_check_uniform(CARPET, "room", [half, start, end])
	var slots := mall.get_node("Casino/SlotMachines")
	var first := (slots.get_node("Slot1") as Node3D).global_position.z
	var second := (slots.get_node("Slot2") as Node3D).global_position.z
	_check_uniform(WALL, "suits", [first, second - first])


## Compares a uniform's default, or the first numbers of it, with the map.
## (Read from the shader's text: without a GPU the engine does not know a
## uniform's default.)
func _check_uniform(shader: Shader, uniform: String, measured: Array[float]) -> void:
	var line := RegEx.create_from_string("uniform \\w+ %s = (?:vec\\d\\()?([-0-9., ]+)" % uniform)
	var found := line.search(shader.code)
	check(found != null, "%s has %s" % [shader.resource_path, uniform])
	if found == null:
		return
	var used := found.get_string(1).split_floats(",")
	for index in measured.size():
		var off := absf(used[index] - measured[index])
		check(off < 0.02, "%s is %s, not %s" % [uniform, measured, used])
