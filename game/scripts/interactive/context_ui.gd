extends CenterContainer

@export var tooltip: Control
@export var interact_key_label: Label
@export var tooltip_label: Label


func _ready() -> void:
	interact_key_label.text = InputMap.action_get_events("interact")[0].as_text().trim_suffix(
		" - Physical"
	)
	visibility_changed.connect(_shown_or_hidden)
	_shown_or_hidden()


## Every player in the mall has one of these; only your own is ever shown.
func _shown_or_hidden() -> void:
	set_process(is_visible_in_tree())
	if is_processing():
		_process(0.0)


func _process(_delta: float) -> void:
	if !Context.object:
		tooltip.hide()
		return

	# With touch controls the Use button stands in for the key.
	(interact_key_label.get_parent() as Control).visible = not InputMode.touch
	tooltip_label.text = Context.tooltip
	if Context.tooltip.is_empty():
		tooltip_label.hide()
	else:
		tooltip_label.show()

	tooltip.show()
