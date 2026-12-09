class_name PlayerAvatar
extends Node3D
## The body other players see: the character model, animated from how fast the
## player moves and whether they crouch. The owning player never sees their own
## (the camera is in its head) but it still casts their shadow.

const MODEL := preload("res://resources/models/characters/player_character.glb")
const SHADER := preload("res://resources/shaders/character.gdshader")
# The model stands 1.84 tall in its own units; a player is 2.2.
const MODEL_SCALE := 1.2
# How fast the feet move back over the floor in each moving animation at normal
# speed, in model units per second (printed by
# tools/character/build_player_character.py). Playback speeds up to match the
# player, up to MAX_PACE: past that the legs whirl, so the feet slide instead.
const WALK_STRIDE_SPEED := 1.349
const RUN_STRIDE_SPEED := 3.075
const CROUCH_STRIDE_SPEED := 1.187
const MAX_PACE := 2.0
# How quickly the animation follows a change of speed or stance.
const BLEND_RATE := 10.0
# One colour per palette texel, in the order the model's UVs use them.
const PALETTE: Array[Color] = [
	Color("cead86"),  # skin
	Color("f4f1de"),  # shirt (replaced by the shirt colour)
	Color("457b9d"),  # trousers
	Color("1e222a"),  # shoes
	Color("8b7547"),  # hair, light
	Color("3e3429"),  # hair, dark
	Color("31251c"),  # eyes and brows
	Color("f4f1de"),  # unused
]
## Shirt colours from the mall palette; each player keeps one (see shirt_for).
const SHIRTS: Array[Color] = [
	Color("f4f1de"),
	Color("ff4b4b"),
	Color("00a896"),
	Color("1e222a"),
]

static var _palette: ImageTexture
static var _materials: Dictionary[int, ShaderMaterial] = {}
static var _tree_root: AnimationNodeBlendTree

## Smoothed ground speed, the blend position of the movement animations.
var speed := 0.0
## 0 standing, 1 crouched, smoothed.
var crouch_weight := 0.0
## Playback speed; negative while walking backwards.
var pace := 1.0
var shirt := 0

var _model: Node3D
var _mesh: MeshInstance3D
var _tree: AnimationTree


func _ready() -> void:
	_model = MODEL.instantiate() as Node3D
	_model.name = "Model"
	# glTF models face +Z; players face -Z.
	_model.rotation.y = PI
	_model.scale = Vector3.ONE * MODEL_SCALE
	add_child(_model)
	_mesh = _model.get_node("CharacterArmature/Skeleton3D/Character") as MeshInstance3D
	var player := _model.get_node("AnimationPlayer") as AnimationPlayer
	for animation_name in player.get_animation_list():
		player.get_animation(animation_name).loop_mode = Animation.LOOP_LINEAR
	_tree = AnimationTree.new()
	_tree.name = "AnimationTree"
	_tree.tree_root = _get_tree_root()
	_model.add_child(_tree)
	_tree.anim_player = _tree.get_path_to(player)
	_tree.active = true
	set_shirt(shirt)
	_apply_parameters()


## A shirt colour that stays the same for a player from visit to visit.
static func shirt_for(display_name: String) -> int:
	return absi(display_name.hash()) % SHIRTS.size()


func set_shirt(index: int) -> void:
	shirt = posmod(index, SHIRTS.size())
	if _mesh != null:
		_mesh.material_override = _material(shirt)


## Your own body: not drawn, but it still casts a shadow.
func set_first_person(first_person: bool) -> void:
	_mesh.cast_shadow = (
		GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY
		if first_person
		else GeometryInstance3D.SHADOW_CASTING_SETTING_ON
	)


## The dedicated server draws nothing, so it skips the animation work.
func set_animating(animating: bool) -> void:
	_tree.active = animating


func is_animating() -> bool:
	return _tree.active


## `local_velocity` is in the player's own frame: -Z ahead, +X to the right.
func update_motion(delta: float, local_velocity: Vector3, crouched: bool) -> void:
	var weight := 1.0 - exp(-BLEND_RATE * delta)
	speed = lerpf(speed, Vector2(local_velocity.x, local_velocity.z).length(), weight)
	crouch_weight = lerpf(crouch_weight, 1.0 if crouched else 0.0, weight)
	if speed < 0.01:
		speed = 0.0
	if absf(crouch_weight - roundf(crouch_weight)) < 0.001:
		crouch_weight = roundf(crouch_weight)
	var backwards := local_velocity.z > 0.1 and local_velocity.z > absf(local_velocity.x)
	pace = _pace() * (-1.0 if backwards else 1.0)
	_apply_parameters()


## The animation that currently has most of the weight.
func dominant_animation() -> StringName:
	if crouch_weight >= 0.5:
		return &"CrouchIdle" if speed < PlayerMovement.CROUCH_SPEED * 0.5 else &"CrouchWalk"
	if speed < PlayerMovement.WALK_SPEED * 0.5:
		return &"Idle"
	if speed < (PlayerMovement.WALK_SPEED + PlayerMovement.SPRINT_SPEED) * 0.5:
		return &"Walk"
	return &"Run"


func get_tree_node() -> AnimationTree:
	return _tree


func get_skeleton() -> Skeleton3D:
	return _model.get_node("CharacterArmature/Skeleton3D") as Skeleton3D


func _apply_parameters() -> void:
	_tree.set(&"parameters/stand/blend_position", speed)
	_tree.set(&"parameters/crouch/blend_position", speed)
	_tree.set(&"parameters/stance/blend_amount", crouch_weight)
	_tree.set(&"parameters/pace/scale", pace)


func _pace() -> float:
	var stride := WALK_STRIDE_SPEED
	if speed > PlayerMovement.WALK_SPEED:
		stride = lerpf(
			WALK_STRIDE_SPEED,
			RUN_STRIDE_SPEED,
			inverse_lerp(
				PlayerMovement.WALK_SPEED,
				PlayerMovement.SPRINT_SPEED,
				minf(speed, PlayerMovement.SPRINT_SPEED)
			)
		)
	var standing := minf(speed / (stride * MODEL_SCALE), MAX_PACE)
	var crouching := minf(speed / (CROUCH_STRIDE_SPEED * MODEL_SCALE), MAX_PACE)
	var moving := lerpf(standing, crouching, crouch_weight)
	# Idle plays at its own speed; the moving pace takes over as the walk blends in.
	return lerpf(1.0, moving, clampf(speed / PlayerMovement.CROUCH_SPEED, 0.0, 1.0))


static func _material(index: int) -> ShaderMaterial:
	if not _materials.has(index):
		if _palette == null:
			var image := Image.create(PALETTE.size(), 1, false, Image.FORMAT_RGB8)
			for texel in PALETTE.size():
				image.set_pixel(texel, 0, PALETTE[texel])
			_palette = ImageTexture.create_from_image(image)
		var material := ShaderMaterial.new()
		material.shader = SHADER
		material.set_shader_parameter(&"palette", _palette)
		material.set_shader_parameter(&"shirt_color", SHIRTS[index])
		_materials[index] = material
	return _materials[index]


## Idle, Walk and Run blended by speed; the crouching pair the same way; the
## two blended by stance; then the whole thing played at `pace`.
static func _get_tree_root() -> AnimationNodeBlendTree:
	if _tree_root != null:
		return _tree_root
	var stand := AnimationNodeBlendSpace1D.new()
	stand.min_space = 0.0
	stand.max_space = PlayerMovement.SPRINT_SPEED
	stand.add_blend_point(_animation(&"Idle"), 0.0, -1, &"Idle")
	stand.add_blend_point(_animation(&"Walk"), PlayerMovement.WALK_SPEED, -1, &"Walk")
	stand.add_blend_point(_animation(&"Run"), PlayerMovement.SPRINT_SPEED, -1, &"Run")
	var crouch := AnimationNodeBlendSpace1D.new()
	crouch.min_space = 0.0
	crouch.max_space = PlayerMovement.CROUCH_SPEED
	crouch.add_blend_point(_animation(&"CrouchIdle"), 0.0, -1, &"CrouchIdle")
	crouch.add_blend_point(
		_animation(&"CrouchWalk"), PlayerMovement.CROUCH_SPEED, -1, &"CrouchWalk"
	)
	var root := AnimationNodeBlendTree.new()
	root.add_node(&"stand", stand, Vector2(0, 0))
	root.add_node(&"crouch", crouch, Vector2(0, 200))
	root.add_node(&"stance", AnimationNodeBlend2.new(), Vector2(250, 100))
	root.add_node(&"pace", AnimationNodeTimeScale.new(), Vector2(450, 100))
	root.connect_node(&"stance", 0, &"stand")
	root.connect_node(&"stance", 1, &"crouch")
	root.connect_node(&"pace", 0, &"stance")
	root.connect_node(&"output", 0, &"pace")
	_tree_root = root
	return root


static func _animation(animation_name: StringName) -> AnimationNodeAnimation:
	var node := AnimationNodeAnimation.new()
	node.animation = animation_name
	return node
