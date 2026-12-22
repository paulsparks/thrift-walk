class_name TableView
extends Node3D
## A player's seat at a card table. While it is open the camera looks down at
## the cloth from the players' side, so the game is played watching the
## table, and the buttons added to it lie on the cloth to be pressed.
##
## A table's script makes one, adds its buttons, and opens it when the table
## is used, next to the game's prompt (AppUI.show_game, docked). The view
## closes by itself when the prompt does: when InputMode leaves CASINO.
##
## It is this player's own view. Nobody else sees the buttons, and the game
## server is only ever asked (the table's game decides what a press does).

signal opened
signal closed

## The least the camera sees up and down, in degrees.
const FIELD := 48.0

# The view that is open: a player sits at one table at a time.
static var _seated: TableView

## How much of the cloth must be in view from side to side, in meters.
var span := 2.9

var _camera := Camera3D.new()
var _before: Camera3D
var _layer := Node3D.new()
var _buttons: Array[TableButton] = []
var _open := false
# Where the camera looks, and how far that is from it.
var _look := Vector3.ZERO
# How wide the game's prompt is on screen, which the view keeps clear of.
var _prompt := 0.0


## A view from `eye` towards `look`, both in the table's space. `look` is on
## the cloth: buttons lie at its height.
func _init(eye: Vector3, look: Vector3) -> void:
	name = "View"
	_look = look
	_camera.position = eye
	_camera.projection = Camera3D.PROJECTION_FRUSTUM
	_camera.near = 0.1
	add_child(_camera)
	_layer.position.y = look.y
	_layer.visible = false
	add_child(_layer)


func _ready() -> void:
	_camera.look_at(to_global(_look), Vector3.UP)
	# (The first camera in a scene starts out as the one in use, so the mall was
	# drawn from a card table until the player arrived.)
	_camera.clear_current(false)
	set_process(false)
	set_process_unhandled_input(false)
	InputMode.changed.connect(_mode_changed)


## Adds a button to the cloth with its middle at `at` (x and z in the table's
## space), `size` meters across and deep. See TableButton for `flat`.
func add_button(caption: String, at: Vector2, size: Vector2, flat: bool = false) -> TableButton:
	var button := TableButton.new(caption, size, flat)
	button.position = Vector3(at.x, 0, at.y)
	_layer.add_child(button)
	_buttons.append(button)
	return button


func is_open() -> bool:
	return _open


## Seats the player: the camera moves to the table. `prompt` is how wide the
## game's prompt is at the side of the screen, in pixels.
func open(prompt: float = 0.0) -> void:
	if _open or Server.is_dedicated():
		return
	if is_instance_valid(_seated):
		_seated.close()
	_seated = self
	_open = true
	_prompt = prompt
	_before = get_viewport().get_camera_3d()
	_camera.make_current()
	_layer.visible = true
	_frame()
	set_process(true)
	set_process_unhandled_input(true)
	opened.emit()


## Gives the camera back to the player.
func close() -> void:
	if not _open:
		return
	_open = false
	_seated = null
	_layer.visible = false
	for button in _buttons:
		button.hovered = false
	set_process(false)
	set_process_unhandled_input(false)
	if is_instance_valid(_before) and _before != _camera and _before.is_inside_tree():
		_before.make_current()
	else:
		_camera.clear_current()
	closed.emit()


## The button at a point on the screen, or null.
func button_at(screen: Vector2) -> TableButton:
	var from := _layer.to_local(_camera.global_position)
	var along := _layer.global_transform.basis.inverse() * _ray(screen)
	if absf(along.y) < 0.001:
		return null
	for button in _buttons:
		# Where the ray meets the height of this button's top.
		var reach := (button.position.y + TableButton.THICK - from.y) / along.y
		if reach > 0.0 and button.contains(from + along * reach):
			return button
	return null


## The way the camera looks through a point on the screen, in the world.
## Worked out here because the camera's own answer leaves out the sideways
## shift of its lens.
func _ray(screen: Vector2) -> Vector3:
	var size := get_viewport().get_visible_rect().size
	var tall := _camera.size / 2.0
	var through := Vector3(
		(screen.x / size.x * 2.0 - 1.0) * tall * size.x / size.y + _camera.frustum_offset.x,
		(1.0 - screen.y / size.y * 2.0) * tall + _camera.frustum_offset.y,
		-_camera.near
	)
	return (_camera.global_transform.basis * through).normalized()


## Where a button's middle is on the screen: for tests.
func screen_point(button: TableButton) -> Vector2:
	return _camera.unproject_position(button.global_position)


func _mode_changed() -> void:
	if _open and InputMode.mode != InputMode.Mode.CASINO:
		close()


func _process(_delta: float) -> void:
	_frame()


## Keeps the table in the part of the screen the prompt leaves free: the
## camera sees wider on a narrow screen, and its picture is slid sideways by
## as much as the prompt covers (the lens is shifted, so the table is still
## seen square on).
func _frame() -> void:
	var screen := get_viewport().get_visible_rect().size
	if screen.x < 1.0 or screen.y < 1.0:
		return
	var aspect := screen.x / screen.y
	var share := clampf(_prompt / screen.x, 0.0, 0.5)
	var far := (_camera.position - _look).length()
	var needed := 2.0 * atan(span / 2.0 / (far * aspect * (1.0 - share)))
	var field := clampf(maxf(deg_to_rad(FIELD), needed), deg_to_rad(30.0), deg_to_rad(100.0))
	var tall := 2.0 * _camera.near * tan(field / 2.0)
	_camera.size = tall
	_camera.frustum_offset = Vector2(share * tall * aspect / 2.0, 0)


func _unhandled_input(event: InputEvent) -> void:
	if not _open or not event is InputEventMouse:
		return
	var over := button_at((event as InputEventMouse).position)
	for button in _buttons:
		button.hovered = button == over
	var click := event as InputEventMouseButton
	if click == null or not click.pressed or click.button_index != MOUSE_BUTTON_LEFT:
		return
	if over != null and over.press():
		get_viewport().set_input_as_handled()
