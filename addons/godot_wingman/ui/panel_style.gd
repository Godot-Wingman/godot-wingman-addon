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


## Fills a button in the accent color: the thing to press first.
static func make_primary(button: Button) -> void:
	var normal_box := make_box(color("accent_color"), 4, 8)
	normal_box.content_margin_top = scaled(3)
	normal_box.content_margin_bottom = scaled(3)
	var hover_box := normal_box.duplicate()
	hover_box.bg_color = color("accent_color").lightened(0.12)
	var disabled_box := normal_box.duplicate()
	disabled_box.bg_color = Color(color("font_color"), 0.08)
	button.add_theme_stylebox_override("normal", normal_box)
	button.add_theme_stylebox_override("hover", hover_box)
	button.add_theme_stylebox_override("pressed", normal_box)
	button.add_theme_stylebox_override("disabled", disabled_box)
	button.add_theme_stylebox_override("focus", StyleBoxEmpty.new())
	var on_accent := Color.WHITE if color("accent_color").get_luminance() < 0.6 else Color.BLACK
	for color_name: String in ["font_color", "font_hover_color", "font_pressed_color", "font_focus_color", "icon_normal_color", "icon_hover_color", "icon_pressed_color"]:
		button.add_theme_color_override(color_name, on_accent)
	button.add_theme_color_override("font_disabled_color", dim_text_color())
	button.add_theme_color_override("icon_disabled_color", dim_text_color())
