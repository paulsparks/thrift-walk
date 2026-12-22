class_name ProductFrame
extends StaticBody3D
const FRAME_SIZE := Vector3(0.6, 0.8, 0.06)
# A picture or model that fails to download is tried again after this many
# seconds, twice as long after each further failure, up to RETRY_MAX_S, until
# Market gives up on it (Market.gave_up).
const RETRY_FIRST_S := 5.0
const RETRY_MAX_S := 120.0
# Shared by every item; the sizes never change, so one resource per kind suffices.
static var _model_shape := _box_shape(ScanModel.DISPLAY_SIZE)
static var _frame_shape := _box_shape(FRAME_SIZE)
var data: Dictionary = {}
## Off while walls hide this item from the camera (see Sightlines).
var seen := true
var _stall := &""
var _image_id := ""
var _scan_id := ""
var _model: Node3D
var _load_version := 0
var _failures := 0
@onready var backing: MeshInstance3D = $Frame
@onready var collider: CollisionShape3D = $CollisionShape3D
@onready var picture: MeshInstance3D = $Picture
@onready var interaction: InteractComponent = $InteractComponent


func _ready() -> void:
	connect("triggered", _inspect)


func update_data(next: Dictionary) -> void:
	data = next
	# Saved coordinates are local to the display surface the item sits on.
	var local := Transform3D(
		Basis(Vector3.UP, data.get("yaw", 0.0) as float),
		Vector3(data.x as float, data.y as float, data.z as float)
	)
	var surface := Market.find_surface(str(data.get("surfaceId", "")))
	if surface and is_inside_tree():
		global_transform = Market.surface_transform(surface) * local
	else:
		transform = local
	var stall := StringName(str(data.get("surfaceId", "")).get_slice("-", 1))
	if stall != _stall:
		if not _stall.is_empty():
			remove_from_group(Sightlines.ITEMS + _stall)
		_stall = stall
		add_to_group(Sightlines.ITEMS + _stall)
	# Hide items whose surface is no longer in the scene instead of floating them.
	visible = surface != null
	collider.disabled = surface == null
	interaction.tooltip = str(data.name)
	if Context.object == self:
		Context.tooltip = interaction.tooltip
	var scan_id := str(data.scanJobId) if data.get("scanJobId") != null else ""
	var image_id := str(data.imageAssetId) if data.get("imageAssetId") != null else ""
	var is_model := not scan_id.is_empty()
	backing.visible = not is_model
	picture.visible = not is_model
	var shape := _model_shape if is_model else _frame_shape
	if collider.shape != shape:
		collider.shape = shape
		collider.position = Vector3(0, 0.4, 0) if is_model else Vector3.ZERO
	if scan_id != _scan_id or image_id != _image_id:
		_scan_id = scan_id
		_image_id = image_id
		_load_version += 1
		_failures = 0
		if is_instance_valid(_model):
			_model.queue_free()
		_model = null
		_load(_load_version)


## Draws this item or not. It stays where it is and can still be used.
func set_seen(value: bool) -> void:
	if seen == value:
		return
	seen = value
	_apply_seen()


## (On layer 0 nothing is drawn. `visible` is taken: see update_data.)
func _apply_seen() -> void:
	for part: Node in find_children("*", "GeometryInstance3D", true, false):
		(part as GeometryInstance3D).layers = 1 if seen else 0


static func _box_shape(size: Vector3) -> BoxShape3D:
	var shape := BoxShape3D.new()
	shape.size = size
	return shape


func _load(version: int) -> void:
	if Server.is_dedicated():
		return
	if _scan_id.is_empty():
		_load_image(_image_id, version)
	else:
		_load_model(_scan_id, version)


func _load_model(id: String, version: int) -> void:
	# A scene, not a node: if this frame is freed meanwhile, nothing is left over.
	var packed: PackedScene = null
	if not Market.gave_up(id, true):
		packed = await Market.model_scene(id)
	if version != _load_version or not is_inside_tree():
		return
	if is_instance_valid(_model):
		_model.queue_free()
	if packed == null:
		# Keep the normal item trigger usable even if the download fails.
		var message := Label3D.new()
		message.text = "Model unavailable"
		message.font_size = 24
		message.position.z = 0.1
		_model = message
		add_child(_model)
		_apply_seen()
		if not Market.gave_up(id, true):
			_retry(version)
		return
	_failures = 0
	_model = packed.instantiate() as Node3D
	add_child(_model)
	_apply_seen()


## Tries the download again later, unless the item changes first.
func _retry(version: int) -> void:
	var wait := minf(RETRY_FIRST_S * pow(2.0, _failures), RETRY_MAX_S) * randf_range(0.75, 1.25)
	_failures += 1
	await get_tree().create_timer(wait).timeout
	if version == _load_version and is_inside_tree():
		_load(version)


func _inspect() -> void:
	AppUI.show_details(data)


func _load_image(id: String, version: int) -> void:
	var texture: Texture2D = null
	if not Market.gave_up(id, false):
		texture = await Market.texture(id)
	if version != _load_version or not is_inside_tree():
		return
	var material := StandardMaterial3D.new()
	material.albedo_texture = texture
	material.albedo_color = Color.WHITE if texture else Color("f4f1de")
	picture.material_override = material
	if texture == null and not id.is_empty() and not Market.gave_up(id, false):
		_retry(version)
	else:
		_failures = 0


func _exit_tree() -> void:
	if Context.object == self:
		Context.object = null
		Context.tooltip = ""
