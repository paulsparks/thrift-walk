extends Node3D
## No backend needed: a remote player's body follows the movement state the
## server sends (speed picks idle, walk or run; the stance picks crouching),
## faces where they look, and the owner's own body only casts a shadow.
const PLAYER := preload("res://scenes/objects/player/player.tscn")
const STEP := 1.0 / 60.0
var _failed := false


func check(condition: bool, description: String) -> void:
	if not condition:
		_failed = true
		push_error("AVATAR_SMOKE_FAIL: " + description)


func _ready() -> void:
	var floor_body := StaticBody3D.new()
	var floor_shape := CollisionShape3D.new()
	var box := BoxShape3D.new()
	box.size = Vector3(40, 0.2, 40)
	floor_shape.shape = box
	floor_body.add_child(floor_shape)
	floor_body.position.y = -1.3
	add_child(floor_body)

	var remote := PLAYER.instantiate() as PlayerController
	remote.display_name = "Remote Visitor"
	add_child(remote)
	remote.set_physics_process(false)
	remote.set_process(false)
	var avatar := remote.playermodel
	var tree := avatar.get_tree_node()
	check(tree.active, "the body animates on a client")
	check(avatar.dominant_animation() == &"Idle", "a new player stands idle")
	check(
		avatar.shirt == PlayerAvatar.shirt_for("Remote Visitor"),
		"the shirt colour comes from the player's name"
	)
	var shirts := {}
	for visitor: String in ["Ann", "Bea", "Cy", "Di", "Ed", "Flo", "Gus", "Hal"]:
		shirts[PlayerAvatar.shirt_for(visitor)] = true
	check(shirts.size() > 1, "visitors do not all wear the same shirt")
	var mesh := avatar.get_node("Model/CharacterArmature/Skeleton3D/Character") as MeshInstance3D
	check(mesh.get_surface_override_material_count() == 1, "the model is one surface")
	check(mesh.material_override is ShaderMaterial, "the body uses the palette shader")
	check(
		mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_ON,
		"someone else's body is drawn"
	)
	var standing_head := _bone_height(avatar, "Head")
	check(standing_head > 0.6 and standing_head < 1.1, "the head is near the top of the player")

	# Walking, sprinting and crouching, as the server reports them.
	var yaw := 0.8
	var forward := Basis(Vector3.UP, yaw) * Vector3.FORWARD
	_drive(remote, forward * PlayerMovement.WALK_SPEED, yaw, false)
	check(avatar.dominant_animation() == &"Walk", "walking speed plays the walk")
	check(avatar.pace > 1.0, "the walk speeds up to the player's pace")
	print("walk pace %.2f" % avatar.pace)
	check(
		(
			absf(
				(tree.get(&"parameters/stand/blend_position") as float) - PlayerMovement.WALK_SPEED
			)
			< 0.1
		),
		"the blend follows the speed"
	)
	check(
		absf(wrapf(remote.rotation.y - yaw, -PI, PI)) < 0.05, "the body turns to the player's yaw"
	)
	_drive(remote, forward * PlayerMovement.SPRINT_SPEED, yaw, false)
	check(avatar.dominant_animation() == &"Run", "sprinting plays the run")
	check(avatar.pace <= PlayerAvatar.MAX_PACE, "the run never plays faster than the cap")
	_drive(remote, -forward * PlayerMovement.WALK_SPEED, yaw, false)
	check(avatar.dominant_animation() == &"Walk", "walking backwards plays the walk")
	check(avatar.pace < 0.0, "in reverse")
	_drive(remote, forward * PlayerMovement.CROUCH_SPEED, yaw, true)
	check(avatar.dominant_animation() == &"CrouchWalk", "moving crouched plays the crouch walk")
	check((tree.get(&"parameters/stance/blend_amount") as float) > 0.95, "the crouch blend is full")
	_drive(remote, Vector3.ZERO, yaw, true)
	check(avatar.dominant_animation() == &"CrouchIdle", "standing still crouched")
	var crouched_head := _bone_height(avatar, "Head")
	print("head height standing %.2f, crouched %.2f" % [standing_head, crouched_head])
	check(crouched_head < standing_head - 0.4, "a crouched body is lower")
	check(crouched_head > -0.4, "but its head stays above the collider's middle")
	_drive(remote, Vector3.ZERO, yaw, false)
	check(avatar.dominant_animation() == &"Idle", "and back to idle")
	check(absf(_bone_height(avatar, "Head") - standing_head) < 0.05, "standing up again")

	# The owner never sees their own body, only its shadow.
	avatar.set_first_person(true)
	check(
		mesh.cast_shadow == GeometryInstance3D.SHADOW_CASTING_SETTING_SHADOWS_ONLY,
		"your own body only casts a shadow"
	)
	# The dedicated server skips the animation.
	avatar.set_animating(false)
	check(not tree.active, "the server does not animate bodies")

	print("AVATAR_SMOKE_" + ("FAIL" if _failed else "PASS"))
	get_tree().quit(1 if _failed else 0)


## Half a second of snapshots, applied the way a client applies them.
func _drive(player: PlayerController, velocity: Vector3, yaw: float, crouched: bool) -> void:
	for tick in 30:
		player._sync_state(player.position, velocity, yaw, 0.0, true, 0, crouched)
		player._apply_remote_server_state(STEP)
		player._update_head_bob(STEP)
		player.playermodel.get_tree_node().advance(STEP)


## Height of a bone above the player's origin (the collider's middle).
func _bone_height(avatar: PlayerAvatar, bone: String) -> float:
	var skeleton := avatar.get_skeleton()
	var index := skeleton.find_bone(bone)
	var pose := skeleton.global_transform * skeleton.get_bone_global_pose(index)
	return pose.origin.y - (avatar.get_parent() as Node3D).global_position.y
