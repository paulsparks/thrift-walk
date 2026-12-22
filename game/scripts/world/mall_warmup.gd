class_name MallWarmup
extends RefCounted
## Has the graphics card prepare the mall's materials while the loading screen
## is still up.
##
## The renderer prepares a material the first time it draws it, and again for
## each combination of lights that falls on it. In a browser that takes some
## tenths of a second each time, with the page frozen, so it used to happen in
## the middle of the game: on turning to the casino's doors for the first time,
## for three seconds. This draws the whole building once, slice by slice from
## the casino to the end of the concourse, behind a plain cover. Before that it
## draws a swatch of each material by itself, a few at a time, as the first
## slice alone would need nearly all of them at once. In between the loading
## screen moves and the connection is kept up.

## The building, seen along -z.
const BUILDING := AABB(Vector3(-11.5, -0.5, -43.0), Vector3(23.0, 7.5, 67.0))
const SLICES := 12
## The swatches are on a layer of their own, the last one.
const SWATCHES := 1 << 19
## After a frame shorter than this (milliseconds) one more swatch is drawn in
## the next. Where the browser has kept the programs, all are quick.
const QUICK_MS := 60
## Where the samples are put (see `_samples`).
const LOBBY := Vector3(0, 1.5, 6.0)
const ROULETTE := Vector3(0, 1.0, 17.2)
const CARD_TABLE := Vector3(0, 1.0, 21.2)
const HIGHLIGHT := preload("res://resources/shaders/highlight.gdshader")

## True while this runs. Nothing may be left out of the picture then.
static var running := false


static func run(mall: Node) -> void:
	if mall == null or running or DisplayServer.get_name() == "headless":
		return
	running = true
	var tree := mall.get_tree()
	var viewport := mall.get_viewport()
	var before := viewport.get_camera_3d()
	var stage := Node3D.new()
	# In front of the 3D view, behind every menu.
	var cover := CanvasLayer.new()
	cover.layer = -100
	var plain := ColorRect.new()
	plain.color = RenderingServer.get_default_clear_color()
	plain.set_anchors_and_offsets_preset(Control.PRESET_FULL_RECT)
	cover.add_child(plain)
	stage.add_child(cover)
	var camera := Camera3D.new()
	var size := viewport.get_visible_rect().size
	var aspect := size.x / maxf(size.y, 1.0)
	var depth := BUILDING.size.z / SLICES
	var middle := BUILDING.get_center()
	camera.set_orthogonal(maxf(BUILDING.size.y, BUILDING.size.x / aspect), 0.05, depth + 0.1)
	stage.add_child(camera)
	mall.add_child(stage)
	camera.make_current()
	var swatches := _swatches(mall, stage)
	swatches.append_array(_samples(stage))
	camera.cull_mask = SWATCHES
	camera.size = maxf(BUILDING.size.x, BUILDING.size.y) * 2.0
	camera.far = BUILDING.size.z
	camera.global_position = Vector3(middle.x, middle.y, BUILDING.end.z)
	var next := 0
	var at_once := 1
	while next < swatches.size():
		var drawn := swatches.slice(next, next + at_once)
		next += at_once
		for swatch: GeometryInstance3D in drawn:
			swatch.visible = true
		var began := Time.get_ticks_msec()
		await RenderingServer.frame_post_draw
		if not is_instance_valid(stage):
			running = false
			return
		for swatch: GeometryInstance3D in drawn:
			swatch.visible = false
		at_once = at_once + 1 if Time.get_ticks_msec() - began < QUICK_MS else 1
	# What this camera does not see cast no shadows so far. Have them drawn anew.
	for node: Node in mall.find_children("*", "OmniLight3D", true, false):
		var light := node as OmniLight3D
		if light.shadow_enabled:
			light.shadow_enabled = false
			light.shadow_enabled = true
	camera.cull_mask = ~SWATCHES
	camera.size = maxf(BUILDING.size.y, BUILDING.size.x / aspect)
	camera.far = depth + 0.1
	for slice in SLICES:
		camera.global_position = Vector3(middle.x, middle.y, BUILDING.end.z - slice * depth)
		await tree.process_frame
		await RenderingServer.frame_post_draw
		if not is_instance_valid(stage):
			# The player left, and the mall with them.
			running = false
			return
	# (Not on to the next camera there is, which would be a card table's.)
	camera.clear_current(false)
	stage.queue_free()
	if is_instance_valid(before):
		before.make_current()
	running = false


## One small model for each program the mall's materials need, hidden for now.
## Each stands for a real model, with its place and size, so the same lights
## fall on it.
static func _swatches(mall: Node, stage: Node3D) -> Array[GeometryInstance3D]:
	var swatches: Array[GeometryInstance3D] = []
	var lone: Array[Light3D] = []
	var casting: Array[Light3D] = []
	for node: Node in mall.find_children("*", "Light3D", true, false):
		var light := node as Light3D
		# A camera that does not see a light's layer leaves the light out.
		light.layers |= SWATCHES
		(casting if light.shadow_enabled else lone).append(light)
	var speck := BoxMesh.new()
	var known: Dictionary[String, bool] = {}
	for node: Node in mall.find_children("*", "MeshInstance3D", true, false):
		var model := node as MeshInstance3D
		if model.mesh == null or not model.is_visible_in_tree():
			continue
		if model.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY:
			continue
		var box := model.global_transform * model.get_aabb()
		var lights := (
			"%s|%d"
			% [
				StaticBatcher._lights_reaching(box, lone) > 0,
				mini(StaticBatcher._lights_reaching(box, casting), 2)
			]
		)
		for surface in model.mesh.get_surface_count():
			var material := model.get_active_material(surface)
			if material == null:
				continue
			var program := _program(material) + lights
			if known.has(program):
				continue
			known[program] = true
			var swatch := MeshInstance3D.new()
			swatch.mesh = speck
			swatch.custom_aabb = model.get_aabb()
			swatch.material_override = material
			swatch.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			swatch.layers = SWATCHES
			swatch.visible = false
			stage.add_child(swatch)
			swatch.global_transform = model.global_transform
			swatches.append(swatch)
	return swatches


## What the renderer needs a program of its own for, near enough: anything this
## takes for the same by mistake is prepared with the slices.
static func _program(material: Material) -> String:
	if material is ShaderMaterial:
		return str((material as ShaderMaterial).shader.get_rid())
	var base := material as BaseMaterial3D
	if base == null:
		return str(material.get_rid())
	return (
		"%d|%d|%d|%s|%s|%s|"
		% [
			base.shading_mode,
			base.transparency,
			base.cull_mode,
			base.vertex_color_use_as_albedo,
			base.normal_enabled,
			base.emission_enabled
		]
	)


## Swatches of what is not in the mall until it is needed: an item with the glow
## round what the player points at, another player with their name, and what
## lies on the casino's tables once somebody plays: chips, cards, and the
## buttons of the player who sits there. Each is where it will be, for the
## lights: chips on the roulette table too.
static func _samples(stage: Node3D) -> Array[GeometryInstance3D]:
	var item := MeshInstance3D.new()
	item.mesh = BoxMesh.new()
	var material := StandardMaterial3D.new()
	var glow := ShaderMaterial.new()
	glow.shader = HIGHLIGHT
	material.next_pass = glow
	item.material_override = material
	item.position = LOBBY
	stage.add_child(item)
	var body := PlayerAvatar.new()
	body.position = LOBBY
	stage.add_child(body)
	# (Made like PlayerController's.)
	var name_plate := Label3D.new()
	name_plate.text = "A"
	name_plate.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	name_plate.position = LOBBY
	stage.add_child(name_plate)
	var chips := ChipStacks.new(1)
	chips.pile(Vector3.ZERO, 1, Color.WHITE, Vector3.ZERO)
	chips.position = ROULETTE
	stage.add_child(chips)
	var felt := CardFelt.new(Vector2(0.4, 0.4))
	felt.add_row(Vector2(0.2, 0.2), 0.1, 0.4).lay("A", PackedInt32Array([0]))
	felt.position = CARD_TABLE
	stage.add_child(felt)
	for flat: bool in [false, true]:
		var button := TableButton.new("A", Vector2(0.3, 0.14), flat)
		button.hovered = true
		button.position = CARD_TABLE
		stage.add_child(button)
	var samples: Array[GeometryInstance3D] = []
	for sample: Node3D in stage.get_children().filter(func(n: Node) -> bool: return n is Node3D):
		var parts := sample.find_children("*", "GeometryInstance3D", true, false)
		parts.push_front(sample)
		for part: Node in parts:
			var model := part as GeometryInstance3D
			if model != null and model.layers != SWATCHES:
				model.layers = SWATCHES
				model.visible = false
				samples.append(model)
	return samples
