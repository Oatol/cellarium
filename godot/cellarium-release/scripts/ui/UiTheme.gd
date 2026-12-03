extends RefCounted
## v0.91.0：全局 UI 主题（统一视觉语言）。
##
## 之前只有 `DevEditorPanel` 有自己的 StyleBox，其余面板（顶栏 / 工具坞 / 环境设置 /
## 显微镜 / 倍速 / 分析 / 小地图）都落在 Godot 默认主题上 —— 灰底、圆角、字号不一，
## 所以整屏看起来是几套风格拼起来的。
##
## 这里把设计稿的 token 做成一个 Theme，运行时挂到 `get_tree().root.theme`，
## 所有 Control（含代码里 new 出来的）一次性继承，不需要逐个面板改。
##
## 纯呈现层：不触碰模拟状态、不进 hash、不影响确定性。
## 调用方：`Main._ready()` 里 `get_tree().root.theme = UI_THEME_SCRIPT.call("build")`。

# ── 设计 token（与 docs/ui/editor-mockup.html 一致）──
const BG: Color = Color("#060c0b")
const PANEL: Color = Color("#0c1513")
const PANEL2: Color = Color("#101b18")
const PANEL3: Color = Color("#16241f")
const LINE: Color = Color("#1d2f2a")
const LINE2: Color = Color("#27403a")
const TEXT: Color = Color("#dbe9e5")
const DIM: Color = Color("#7b918c")
const DIM2: Color = Color("#556863")
const ACCENT: Color = Color("#5ce0c0")
const ACCENT_DIM: Color = Color("#2f7f6d")
const WARN: Color = Color("#f0b45c")
const DANGER: Color = Color("#e8697a")

const FONT_SIZE: int = 13
const FONT_SIZE_SMALL: int = 11

static func _flat(bg: Color, border: Color, radius: int = 6, border_width: int = 1) -> StyleBoxFlat:
	var box: StyleBoxFlat = StyleBoxFlat.new()
	box.bg_color = bg
	box.border_color = border
	box.set_border_width_all(border_width)
	box.set_corner_radius_all(radius)
	box.content_margin_left = 8.0
	box.content_margin_right = 8.0
	box.content_margin_top = 4.0
	box.content_margin_bottom = 4.0
	return box

static func _empty() -> StyleBoxEmpty:
	return StyleBoxEmpty.new()

## 圆形 grabber 贴图：默认主题的抓取点偏亮，在深底上扎眼。
static func _grabber(size: int, fill: Color, ring: Color) -> ImageTexture:
	var image: Image = Image.create(size, size, false, Image.FORMAT_RGBA8)
	var center: float = (float(size) - 1.0) * 0.5
	var radius: float = center
	for y in range(size):
		for x in range(size):
			var d: float = Vector2(float(x) - center, float(y) - center).length()
			if d <= radius - 1.0:
				image.set_pixel(x, y, fill)
			elif d <= radius:
				image.set_pixel(x, y, ring)
			else:
				image.set_pixel(x, y, Color(0, 0, 0, 0))
	return ImageTexture.create_from_image(image)

static func build() -> Theme:
	var theme: Theme = Theme.new()
	theme.default_font_size = FONT_SIZE

	# ── 面板 ──
	theme.set_stylebox("panel", "PanelContainer", _flat(PANEL, LINE, 8))
	theme.set_stylebox("panel", "Panel", _flat(PANEL, LINE, 8))
	theme.set_stylebox("panel", "PopupMenu", _flat(PANEL2, LINE2, 6))
	theme.set_stylebox("panel", "TooltipPanel", _flat(PANEL3, LINE2, 5))

	# ── 文字 ──
	theme.set_color("font_color", "Label", TEXT)
	theme.set_color("font_color", "TooltipLabel", DIM)
	theme.set_color("font_color", "PopupMenu", TEXT)
	theme.set_color("font_hover_color", "PopupMenu", ACCENT)
	theme.set_color("font_color", "MenuButton", DIM)
	theme.set_color("font_color", "CheckBox", DIM)
	theme.set_color("font_pressed_color", "CheckBox", ACCENT)
	theme.set_color("font_hover_color", "CheckBox", TEXT)

	# ── 按钮 ──
	theme.set_stylebox("normal", "Button", _flat(PANEL2, LINE, 6))
	theme.set_stylebox("hover", "Button", _flat(PANEL3, ACCENT_DIM, 6))
	theme.set_stylebox("pressed", "Button", _flat(PANEL3, ACCENT_DIM, 6))
	theme.set_stylebox("disabled", "Button", _flat(PANEL, LINE, 6))
	theme.set_stylebox("focus", "Button", _empty())
	theme.set_color("font_color", "Button", DIM)
	theme.set_color("font_hover_color", "Button", TEXT)
	theme.set_color("font_pressed_color", "Button", ACCENT)
	theme.set_color("font_disabled_color", "Button", DIM2)

	# ── 输入 ──
	theme.set_stylebox("normal", "LineEdit", _flat(BG, LINE2, 5))
	theme.set_stylebox("focus", "LineEdit", _flat(BG, ACCENT_DIM, 5))
	theme.set_color("font_color", "LineEdit", TEXT)
	theme.set_color("caret_color", "LineEdit", ACCENT)
	theme.set_color("selection_color", "LineEdit", Color(ACCENT.r, ACCENT.g, ACCENT.b, 0.25))
	theme.set_color("font_color", "SpinBox", TEXT)

	theme.set_stylebox("normal", "OptionButton", _flat(PANEL2, LINE, 6))
	theme.set_stylebox("hover", "OptionButton", _flat(PANEL3, ACCENT_DIM, 6))
	theme.set_stylebox("pressed", "OptionButton", _flat(PANEL3, ACCENT_DIM, 6))
	theme.set_color("font_color", "OptionButton", TEXT)

	# ── 滑块 ──
	var track: StyleBoxFlat = _flat(PANEL3, PANEL3, 2, 0)
	track.content_margin_top = 1.0
	track.content_margin_bottom = 1.0
	theme.set_stylebox("slider", "HSlider", track)
	var fill: StyleBoxFlat = _flat(ACCENT_DIM, ACCENT_DIM, 2, 0)
	fill.content_margin_top = 1.0
	fill.content_margin_bottom = 1.0
	theme.set_stylebox("grabber_area", "HSlider", fill)
	theme.set_stylebox("grabber_area_highlight", "HSlider", fill)
	theme.set_icon("grabber", "HSlider", _grabber(12, ACCENT, Color(0, 0, 0, 0)))
	theme.set_icon("grabber_highlight", "HSlider", _grabber(14, ACCENT, Color(ACCENT.r, ACCENT.g, ACCENT.b, 0.35)))

	# ── 滚动条 ──
	for bar_type in ["VScrollBar", "HScrollBar"]:
		var bg: StyleBoxFlat = _flat(Color(0, 0, 0, 0), Color(0, 0, 0, 0), 3, 0)
		bg.content_margin_left = 2.0
		bg.content_margin_right = 2.0
		theme.set_stylebox("scroll", bar_type, bg)
		theme.set_stylebox("grabber", bar_type, _flat(LINE2, LINE2, 3, 0))
		theme.set_stylebox("grabber_highlight", bar_type, _flat(ACCENT_DIM, ACCENT_DIM, 3, 0))
		theme.set_stylebox("grabber_pressed", bar_type, _flat(ACCENT, ACCENT, 3, 0))

	# ── 其它 ──
	theme.set_color("font_color", "RichTextLabel", TEXT)
	theme.set_color("default_color", "RichTextLabel", TEXT)
	theme.set_constant("separation", "VBoxContainer", 6)
	theme.set_constant("separation", "HBoxContainer", 6)
	theme.set_constant("h_separation", "GridContainer", 8)
	theme.set_constant("v_separation", "GridContainer", 6)
	return theme
