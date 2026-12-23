@tool
extends RefCounted
## The look shared by the parts of the Godot Wingman panel, taken from the editor theme so
## the panel follows the person's theme, accent color and editor scale.

## Godot has no separate settings gear: this is the only gear among its editor icons.
const SETTINGS_ICON := "GDScript"


static func color(color_name: String) -> Color:
	return EditorInterface.get_editor_theme().get_color(color_name, "Editor")


static func icon(icon_name: String) -> Texture2D:
	return EditorInterface.get_editor_theme().get_icon(icon_name, "EditorIcons")


static func font(font_name: String) -> Font:
	return EditorInterface.get_editor_theme().get_font(font_name, "EditorFonts")


static func small_font_size() -> int:
	return int(EditorInterface.get_editor_theme().get_font_size("main_size", "EditorFonts") * 0.88)


static func scaled(pixels: float) -> int:
	return int(pixels * EditorInterface.get_editor_scale())


static func is_dark_theme() -> bool:
	return color("base_color").get_luminance() < 0.5


static func card_color() -> Color:
	return color("base_color").lerp(color("font_color"), 0.06)


static func dim_text_color() -> Color:
	return Color(color("font_color"), 0.6)


static func make_box(background: Color, corner_radius: int, padding: float) -> StyleBoxFlat:
	var box := StyleBoxFlat.new()
	box.bg_color = background
	box.set_corner_radius_all(scaled(corner_radius) if corner_radius < 99 else 99)
	box.set_content_margin_all(padding * EditorInterface.get_editor_scale())
	box.anti_aliasing = true
	return box


## A box with a thin line around it: cards, and the ask that waits for an answer (then
## the line has the warning color).
static func make_card_box(border_color: Color, background: Color = card_color()) -> StyleBoxFlat:
	var box := make_box(background, 6, 8)
	box.set_border_width_all(int(maxf(1.0, EditorInterface.get_editor_scale())))
	box.border_color = border_color
	return box


## One cut-off line of dim text, with the whole line in the tooltip.
static func make_small_label(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.clip_text = true
	label.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	label.mouse_filter = Control.MOUSE_FILTER_PASS
	label.add_theme_color_override("font_color", dim_text_color())
	return label


## Dim text that wraps onto as many lines as it needs.
static func make_hint(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	label.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	label.add_theme_color_override("font_color", dim_text_color())
	return label


## The editor theme puts space around every label. Without it, lines are close together and
## start where the text above them starts.
static func remove_padding(label: Label) -> void:
	label.add_theme_stylebox_override("normal", StyleBoxEmpty.new())


## A button that looks like the text beside it: no background and no space around it. The
## widest state decides the space, so all of them are set.
static func make_plain(button: Button) -> void:
	button.flat = true
	button.alignment = HORIZONTAL_ALIGNMENT_LEFT
	button.clip_text = true
	button.text_overrun_behavior = TextServer.OVERRUN_TRIM_ELLIPSIS
	button.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	button.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	for state: String in ["normal", "hover", "pressed", "hover_pressed", "disabled", "focus"]:
		button.add_theme_stylebox_override(state, StyleBoxEmpty.new())


static func make_bold_label(text: String) -> Label:
	var label := Label.new()
	label.text = text
	label.add_theme_font_override("font", font("bold"))
	return label


static func make_dot(dot_color: Color) -> Panel:
	var dot := Panel.new()
	dot.custom_minimum_size = Vector2(scaled(7), scaled(7))
	dot.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	dot.mouse_filter = Control.MOUSE_FILTER_IGNORE
	dot.add_theme_stylebox_override("panel", make_box(dot_color, 99, 0))
	return dot


## Text that opens a web page or does a small thing, in the accent color.
static func make_link(text: String, on_pressed: Callable) -> LinkButton:
	var link := LinkButton.new()
	link.text = text
	link.underline = LinkButton.UNDERLINE_MODE_ON_HOVER
	link.add_theme_color_override("font_color", color("accent_color").lightened(0.25))
	link.pressed.connect(on_pressed)
	return link


## A line as thin as the editor scale allows.
static func make_line() -> Control:
	var line := Panel.new()
	line.custom_minimum_size.y = maxi(1, scaled(1))
	line.mouse_filter = Control.MOUSE_FILTER_IGNORE
	line.add_theme_stylebox_override("panel", make_box(line_color(), 0, 0))
	return line


static func line_color() -> Color:
	return Color(color("font_color"), 0.12)


## A row of a list: no box, only space around the text.
static func make_row_box(is_selected: bool = false) -> StyleBoxFlat:
	var box := make_box(Color(color("font_color"), 0.06 if is_selected else 0.0), 0, 4)
	box.content_margin_top = scaled(6)
	box.content_margin_bottom = scaled(6)
	return box


## The box around what the person wrote.
static func make_bubble_box() -> StyleBoxFlat:
	var box := make_box(Color(color("font_color"), 0.1), 10, 10)
	box.content_margin_top = scaled(6)
	box.content_margin_bottom = scaled(6)
	return box


## A select that looks like a word with an arrow behind it.
static func make_text_select(select: OptionButton) -> void:
	select.fit_to_longest_item = false
	select.flat = true
	select.mouse_default_cursor_shape = Control.CURSOR_POINTING_HAND
	for state: String in ["normal", "hover", "pressed", "hover_pressed", "disabled", "focus"]:
		select.add_theme_stylebox_override(state, StyleBoxEmpty.new())
	select.add_theme_constant_override("arrow_margin", 0)
	select.add_theme_constant_override("h_separation", scaled(3))


## Fills a button in the accent color: the thing to press first.
static func make_primary(button: Button) -> void:
	_fill(button, color("accent_color"), 4)


## Fills a button in the color of the text (light in a dark theme): Save and Send, which are
## there all the time and should not shout.
static func make_light(button: Button) -> void:
	_fill(button, color("font_color"), 6)


static func _fill(button: Button, fill_color: Color, corner_radius: int) -> void:
	var normal_box := make_box(fill_color, corner_radius, 8)
	normal_box.content_margin_top = scaled(3)
	normal_box.content_margin_bottom = scaled(3)
	var hover_box := normal_box.duplicate()
	hover_box.bg_color = fill_color.lightened(0.12)
	var disabled_box := normal_box.duplicate()
	disabled_box.bg_color = Color(color("font_color"), 0.08)
	button.add_theme_stylebox_override("normal", normal_box)
	button.add_theme_stylebox_override("hover", hover_box)
	button.add_theme_stylebox_override("pressed", normal_box)
	button.add_theme_stylebox_override("disabled", disabled_box)
	button.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	var text_color := Color.WHITE if fill_color.get_luminance() < 0.6 else Color.BLACK
	for color_name: String in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "icon_normal_color", "icon_hover_color", "icon_pressed_color"]:
		button.add_theme_color_override(color_name, text_color)
	button.add_theme_color_override("font_disabled_color", dim_text_color())
	button.add_theme_color_override("icon_disabled_color", dim_text_color())


## A light button with only an icon, as a circle.
static func make_round_light(button: Button) -> void:
	make_light(button)
	for state: String in ["normal", "hover", "pressed", "disabled"]:
		var box: StyleBoxFlat = button.get_theme_stylebox(state).duplicate()
		box.set_corner_radius_all(99)
		box.set_content_margin_all(scaled(5))
		button.add_theme_stylebox_override(state, box)
	button.icon_alignment = HORIZONTAL_ALIGNMENT_CENTER
	button.size_flags_vertical = Control.SIZE_SHRINK_END
