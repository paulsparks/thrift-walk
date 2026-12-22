class_name ArcadeRow
extends Node3D
## The arcade cabinets in the lobby (this node's children). Each screen plays a
## thrift game to nobody, with things that are on display in the stalls right
## now: a cart catching what falls (THRIFT DROP), a claw machine (LUCKY CLAW),
## and one find at a time with its name and stall (TOP FINDS).
## The screens are drawn by arcade_screen.gdshader; this script gives them
## their pictures.
##
## The cabinets share a few pictures, so little is downloaded, and only once
## the row has been in view. Places that no item fills show drawings.

const TITLES: Array[String] = ["THRIFT DROP", "TOP FINDS", "LUCKY CLAW"]
const FINDS := 1
## Pictures shared by the row, and how many of them one screen shows. Each
## cabinet starts `PER_SCREEN / 2` further along.
const PICTURES := 6
const PER_SCREEN := 4
## One picture makes way for another item this often, while in view.
const SWAP_SECONDS := 30.0
## How long TOP FINDS shows each thing, and how long it takes to turn it over.
const FIND_SECONDS := 5.0
const TURN_SECONDS := 0.3
const NAME_LIMIT := 18
## A picture's place in the texture the screens share: a square of this many
## pixels, and the clear edge inside it (both as in arcade_screen.gdshader).
const CELL := 128
const MARGIN := 4
const DRAWINGS := preload("res://resources/textures/mall/arcade_items.png")
const FONT := preload("res://resources/fonts/SimplyMono-Bold.ttf")
const INK := Color("1e222a")
const PAPER := Color("f4f1de")

# What each picture shows: an entry of Market.placements, or {} for a drawing.
var _items: Array[Dictionary] = []
# The picture being downloaded for each place, or "".
var _coming: Array[String] = []
var _screens: Array[ShaderMaterial] = []
# What every screen draws from, one layer for each of the row's pictures.
var _pictures := Texture2DArray.new()
var _drawings: Array[Image] = []
var _find_label: Label3D
var _find_screen := -1
var _find := 0
var _find_time := 0.0
var _swap_time := 0.0
var _swap_next := 0
var _view: VisibleOnScreenNotifier3D


func _ready() -> void:
	set_process(false)
	if Server.is_dedicated():
		return
	_cut_drawings()
	var layers: Array[Image] = []
	for slot in PICTURES:
		layers.append(_mounted(_drawings[slot % _drawings.size()], false))
	_pictures.create_from_images(layers)
	var box := AABB()
	for cabinet: Node3D in get_children():
		var spot := AABB(cabinet.position - Vector3(0.6, 0, 0.6), Vector3(1.2, 2.0, 1.2))
		box = spot if _screens.is_empty() else box.merge(spot)
		_set_up(cabinet, _screens.size())
	for slot in PICTURES:
		_items.append({})
		_coming.append("")
	_label_find()
	_view = VisibleOnScreenNotifier3D.new()
	_view.aabb = box
	add_child(_view)
	_view.screen_entered.connect(_wake)
	_view.screen_exited.connect(set_process.bind(false))
	Market.refreshed.connect(_on_refreshed)


func _process(delta: float) -> void:
	_swap_time += delta
	if _swap_time >= SWAP_SECONDS:
		_swap_time = 0.0
		_choose(_swap_next)
		_swap_next = (_swap_next + 1) % PICTURES
	if _find_screen < 0:
		return
	_find_time += delta
	if _find_time >= FIND_SECONDS:
		_find_time = 0.0
		_find = (_find + 1) % PER_SCREEN
		_screens[_find_screen].set_shader_parameter("find", _find)
		_label_find()
	var turned := minf(_find_time, FIND_SECONDS - _find_time) / TURN_SECONDS
	_screens[_find_screen].set_shader_parameter("turned", clampf(turned, 0.0, 1.0))


## What picture `slot` shows: an entry of Market.placements, or {} for a drawing.
func shown(slot: int) -> Dictionary:
	return _items[slot]


## Fills every place whose item is gone or has another picture now, or that
## never had one. The others take over what else changed, such as the name.
func refill() -> void:
	for slot in PICTURES:
		if not _items[slot].is_empty():
			var item: Dictionary = Market.placements.get(str(_items[slot].id), {})
			if _picture_id(item) == _picture_id(_items[slot]):
				_items[slot] = item
				continue
			_put(slot, {}, _drawings[slot % _drawings.size()])
		_choose(slot)
	_label_find()


func _set_up(cabinet: Node3D, index: int) -> void:
	var game := index % TITLES.size()
	var screen := cabinet.get_node("Screen") as MeshInstance3D
	# Every cabinet is the same scene, and shares its material until now.
	var material := screen.get_active_material(0).duplicate() as ShaderMaterial
	material.set_shader_parameter("game", game)
	material.set_shader_parameter("pictures", _pictures)
	material.set_shader_parameter("first", _slot(index, 0))
	screen.set_surface_override_material(0, material)
	_screens.append(material)
	_write(cabinet, Vector3(0, 1.85, 0.238), 0.095, INK).text = TITLES[game]
	if game == FINDS and _find_screen < 0:
		_find_screen = index
		_find_label = _write(cabinet, Vector3(0, 1.171, 0.128), 0.044, PAPER)


## A line of print on a cabinet, `height` meters tall.
func _write(cabinet: Node3D, at: Vector3, height: float, color: Color) -> Label3D:
	var label := Label3D.new()
	label.font = FONT
	label.font_size = 48
	label.outline_size = 0
	label.pixel_size = height / 48.0
	label.modulate = color
	label.line_spacing = -8.0
	label.double_sided = false
	label.texture_filter = BaseMaterial3D.TEXTURE_FILTER_LINEAR_WITH_MIPMAPS
	label.position = at
	cabinet.add_child(label)
	return label


## The drawings are one above the other in one file.
func _cut_drawings() -> void:
	var sheet := DRAWINGS.get_image()
	var size := sheet.get_width()
	for index in sheet.get_height() / size:
		var drawing := sheet.get_region(Rect2i(0, index * size, size, size))
		_drawings.append(drawing.get_region(drawing.get_used_rect()))


func _wake() -> void:
	set_process(true)
	refill()


func _on_refreshed() -> void:
	# Out of view, this waits for _wake.
	if is_processing():
		refill()


## Picks an item at random for this place, out of those on display whose
## picture is not in the row already, or on its way there. Without one the place
## stays as it is.
func _choose(slot: int) -> void:
	if not _coming[slot].is_empty():
		return
	var taken := _coming.duplicate()
	for item in _items:
		taken.append(_picture_id(item))
	var free: Array[Dictionary] = []
	for placement: Dictionary in Market.placements.values():
		var id := _picture_id(placement)
		if not id.is_empty() and not taken.has(id):
			free.append(placement)
	if free.is_empty():
		return
	var item: Dictionary = free.pick_random()
	var wanted := _picture_id(item)
	_coming[slot] = wanted
	var picture := await Market.texture(wanted, true, _is_scan(item), true)
	_coming[slot] = ""
	if not is_inside_tree() or picture == null:
		return
	# The world may have moved on.
	item = Market.placements.get(str(item.id), {})
	if _picture_id(item) == wanted:
		_put(slot, item, picture.get_image())


func _put(slot: int, item: Dictionary, picture: Image) -> void:
	_items[slot] = item
	_show(slot, picture)
	_label_find()


func _show(slot: int, picture: Image) -> void:
	_pictures.update_layer(_mounted(picture, _is_scan(_items[slot])), slot)


## A picture as the screens want it: standing at the bottom of a square, with a
## clear margin all round (see `item` in the shader).
static func _mounted(picture: Image, scan: bool) -> Image:
	var room := CELL - 2 * MARGIN
	var image := picture.duplicate() as Image
	image.clear_mipmaps()
	image.convert(Image.FORMAT_RGBA8)
	var factor := float(room) / maxi(image.get_width(), image.get_height())
	if not is_equal_approx(factor, 1.0):
		image.resize(
			maxi(1, roundi(image.get_width() * factor)),
			maxi(1, roundi(image.get_height() * factor))
		)
	if scan:
		# Scans' pictures are dark; a screen glows.
		image.adjust_bcs(1.7, 1.0, 1.25)
	var mount := Image.create_empty(CELL, CELL, false, Image.FORMAT_RGBA8)
	@warning_ignore("integer_division")
	var corner := Vector2i((CELL - image.get_width()) / 2, CELL - MARGIN - image.get_height())
	mount.blit_rect(image, Rect2i(Vector2i.ZERO, image.get_size()), corner)
	mount.generate_mipmaps()
	return mount


## Which of the row's pictures a screen has in one of its places.
static func _slot(screen: int, place: int) -> int:
	return (screen * PER_SCREEN / 2 + place) % PICTURES


func _label_find() -> void:
	if _find_label == null:
		return
	var item := _items[_slot(_find_screen, _find)]
	if item.is_empty():
		_find_label.text = "WHAT WILL YOU FIND?\nVISIT THE STALLS"
		return
	var item_name := str(item.get("name", "")).strip_edges()
	if item_name.length() > NAME_LIMIT:
		item_name = item_name.left(NAME_LIMIT - 1).strip_edges() + "…"
	# "stall-3-table-left"
	var stall := str(item.get("surfaceId", "")).get_slice("-", 1)
	_find_label.text = "%s\nSTALL %s" % [item_name.to_upper(), stall]


static func _is_scan(item: Dictionary) -> bool:
	return item.get("scanJobId") != null and not str(item.scanJobId).is_empty()


static func _picture_id(item: Dictionary) -> String:
	if _is_scan(item):
		return str(item.scanJobId)
	return str(item.imageAssetId) if item.get("imageAssetId") != null else ""
