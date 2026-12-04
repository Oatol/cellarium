extends PanelContainer
## v0.92.0：创建培养皿（新建实验）。
##
## 设计稿里的四个界面之一。这里把「皿尺寸 / 容量上限 / 初始投放 / 光照 / 食物 / 温度」
## 收在一张表单里，点「开始新培养皿」= 应用环境参数 → 重建场 → 灭菌 → 按环形投放 N 个合子。
##
## 边界：
##   · 环境参数沿用「环境设置」面板的既有做法，直接写 `EnvironmentManager`（那些是配置，
##     不是每 tick 的模拟状态）。
##   · **清空与投放走 `CommandBus`**，保持「唯一写入口」—— 所以它们下一 tick 才生效，
##     顺序是「先灭菌、再投放」。

signal dish_started(summary: String)

const ENV_PRESET_KEYS: Array[String] = [
	"nutrient_density", "temperature", "oxygen_fraction",
	"light_intensity", "light_source_mode", "light_range", "light_angle_deg", "light_falloff",
]

@export var organism_manager_path: NodePath = ^"/root/Main/Simulation/OrganismManager"
@export var environment_path: NodePath = ^"/root/Main/Simulation/EnvironmentManager"
@export var command_bus_path: NodePath = ^"/root/Main/Simulation/CommandBus"
@export var camera_path: NodePath = ^"/root/Main/Camera2D"

var organism_manager: Node = null
var environment_manager: Node = null
var command_bus: Node = null
var camera: Node = null

var _name_edit: LineEdit = null
var _sliders: Dictionary = {}
var _value_labels: Dictionary = {}
var _hint: Label = null

func _ready() -> void:
	organism_manager = _find_node(organism_manager_path, "Simulation/OrganismManager")
	environment_manager = _find_node(environment_path, "Simulation/EnvironmentManager")
	command_bus = _find_node(command_bus_path, "Simulation/CommandBus")
	camera = _resolve_camera()
	_build()
	call_deferred("_place_centered")

func _find_node(primary: NodePath, scene_relative: String) -> Node:
	var found: Node = get_node_or_null(primary)
	if found != null:
		return found
	var scene: Node = get_tree().current_scene
	if scene != null:
		found = scene.get_node_or_null(scene_relative)
		if found != null:
			return found
	return get_node_or_null("../" + scene_relative)

func _resolve_camera() -> Node:
	var viewport: Viewport = get_viewport()
	if viewport != null:
		var active: Camera2D = viewport.get_camera_2d()
		if active != null:
			return active
	return _find_node(camera_path, "Camera2D")

## 居中、固定宽度。不依赖 .tscn 的锚点（缺 layout_mode 时锚点会被忽略）。
func _place_centered() -> void:
	var viewport_rect: Rect2 = get_viewport_rect()
	var target: Vector2 = Vector2(440.0, minf(560.0, viewport_rect.size.y - 120.0))
	set_anchors_preset(Control.PRESET_TOP_LEFT)
	size = target
	position = (viewport_rect.size - target) * 0.5

func _build() -> void:
	for child in get_children():
		if child.name != "ChromeRoot":
			child.queue_free()
	var margin: MarginContainer = MarginContainer.new()
	margin.add_theme_constant_override("margin_left", 12)
	margin.add_theme_constant_override("margin_right", 12)
	margin.add_theme_constant_override("margin_top", 8)
	margin.add_theme_constant_override("margin_bottom", 10)
	var scroll: ScrollContainer = ScrollContainer.new()
	scroll.horizontal_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED
	scroll.size_flags_vertical = Control.SIZE_EXPAND_FILL
	var box: VBoxContainer = VBoxContainer.new()
	box.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	box.add_theme_constant_override("separation", 4)

	box.add_child(_title("名称 · NAME"))
	_name_edit = LineEdit.new()
	_name_edit.text = "培养皿 %d" % int(Time.get_ticks_msec() % 1000)
	_name_edit.placeholder_text = "给这次实验起个名字"
	box.add_child(_name_edit)

	box.add_child(_title("皿 · DISH"))
	_add_row(box, "dish_radius", "皿半径", 120.0, 480.0, 1.0, _env_value("dish_radius", 240.0), " 单位",
		"培养皿半径。改它同时影响物理边界、光场覆盖与相机钳制")
	_add_row(box, "max_cell_capacity", "容量上限", 500.0, 20000.0, 100.0, _capacity(), " 个",
		"全局细胞容量保护。到顶后不再分裂 —— 这是「长到某个数量就停」的硬闸门")
	_add_row(box, "spawn_count", "初始投放", 1.0, 64.0, 1.0, 4.0, " 个",
		"开局投放多少个合子（各自独立个体）")
	_add_row(box, "spawn_ring", "投放半径", 0.05, 0.9, 0.01, 0.25, " ×R",
		"投放点所在的环形半径（相对皿半径）。0 全部堆在皿心")

	box.add_child(_title("光照 · LIGHT"))
	_add_row(box, "light_intensity", "光照强度", 0.0, 2.0, 0.01, _env_value("light_intensity", 0.6), "",
		"光源峰值亮度。break-even 光照 = 基础代谢 / 光合速率（当前约 0.15）")
	_add_row(box, "light_range", "光照范围", 0.2, 2.0, 0.01, _env_value("light_range", 0.70), "",
		"按皿半径归一化。越小光斑越小、暗区越大、承载量越低")
	_add_row(box, "light_source_mode", "光源模式", 0.0, 2.0, 1.0, _env_value("light_source_mode", 2.0), "",
		"0 全皿均匀 / 1 边缘定向 / 2 中心点光")

	box.add_child(_title("食物 · FOOD"))
	_add_row(box, "nutrient_density", "初始食物", 0.0, 4.0, 0.05, _env_value("nutrient_density", 1.0), "",
		"初始营养场浓度。注意：v0.90 起异养细胞吃的是**颗粒**，这项只影响初始场与趋化气味")
	_add_row(box, "food_spawn_interval", "投放间隔", 1.0, 60.0, 1.0, _env_value("food_spawn_interval", 6.0), " tick",
		"每隔多少 tick 投放一个食物颗粒。越小食物越充足")

	box.add_child(_title("温度 · TEMPERATURE"))
	_add_row(box, "temperature", "温度", 260.0, 320.0, 1.0, _env_value("temperature", 273.0), " K",
		"温度场初值。偏离 273 K 会产生附加代谢成本（「耐温」trait 可抵消）")

	_hint = Label.new()
	_hint.add_theme_font_size_override("font_size", 9)
	_hint.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	_hint.text = "点「开始」会先清空皿内全部细胞，再按上面参数重建环境并投放。"
	box.add_child(_hint)

	var buttons: HBoxContainer = HBoxContainer.new()
	buttons.alignment = BoxContainer.ALIGNMENT_END
	var cancel: Button = Button.new()
	cancel.text = "取消"
	cancel.pressed.connect(func() -> void: visible = false)
	var start: Button = Button.new()
	start.text = "开始新培养皿"
	start.pressed.connect(_on_start_pressed)
	buttons.add_child(cancel)
	buttons.add_child(start)
	box.add_child(buttons)

	scroll.add_child(box)
	margin.add_child(scroll)
	add_child(margin)

func _title(text_value: String) -> Label:
	var label: Label = Label.new()
	label.text = text_value
	label.add_theme_font_size_override("font_size", 10)
	label.add_theme_color_override("font_color", Color(0.36, 0.88, 0.75))
	return label

func _add_row(box: VBoxContainer, key: String, label_text: String, minimum: float, maximum: float,
		step: float, value: float, suffix: String, tip: String) -> void:
	var row: HBoxContainer = HBoxContainer.new()
	var label: Label = Label.new()
	label.text = label_text
	label.custom_minimum_size = Vector2(76, 0)
	label.add_theme_font_size_override("font_size", 10)
	label.tooltip_text = tip
	var slider: HSlider = HSlider.new()
	slider.min_value = minimum
	slider.max_value = maximum
	slider.step = step
	slider.value = clampf(value, minimum, maximum)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.custom_minimum_size = Vector2(140, 0)
	slider.tooltip_text = tip
	var value_label: Label = Label.new()
	value_label.custom_minimum_size = Vector2(62, 0)
	value_label.add_theme_font_size_override("font_size", 10)
	value_label.tooltip_text = tip
	slider.value_changed.connect(_on_value_changed.bind(key, suffix))
	row.add_child(label)
	row.add_child(slider)
	row.add_child(value_label)
	box.add_child(row)
	_sliders[key] = slider
	_value_labels[key] = value_label
	_on_value_changed(slider.value, key, suffix)

func _on_value_changed(value: float, key: String, suffix: String) -> void:
	var label: Label = _value_labels.get(key) as Label
	if label == null:
		return
	var slider: HSlider = _sliders.get(key) as HSlider
	if slider != null and is_equal_approx(slider.step, 1.0):
		label.text = "%d%s" % [int(round(value)), suffix]
	else:
		label.text = "%.2f%s" % [value, suffix]

func _value(key: String) -> float:
	var slider: HSlider = _sliders.get(key) as HSlider
	return float(slider.value) if slider != null else 0.0

func _env_value(key: String, fallback: float) -> float:
	if environment_manager == null:
		return fallback
	var raw: Variant = environment_manager.get(key)
	return float(raw) if raw != null else fallback

func _capacity() -> float:
	if organism_manager == null:
		return 8000.0
	var cells: RefCounted = organism_manager.get("cells") as RefCounted
	if cells == null:
		return 8000.0
	return float(cells.get("max_cell_capacity"))

func _on_start_pressed() -> void:
	if environment_manager == null:
		return
	var radius: float = _value("dish_radius")
	var capacity: int = int(round(_value("max_cell_capacity")))
	var count: int = maxi(1, int(round(_value("spawn_count"))))
	var ring: float = radius * _value("spawn_ring")

	# 1) 环境参数（配置，直接写；与「环境设置」面板同一套 key）。
	environment_manager.set("dish_radius", radius)
	environment_manager.set("nutrient_density", _value("nutrient_density"))
	environment_manager.set("temperature", _value("temperature"))
	environment_manager.set("light_intensity", _value("light_intensity"))
	environment_manager.set("light_range", _value("light_range"))
	environment_manager.set("light_source_mode", int(round(_value("light_source_mode"))))
	environment_manager.set("food_spawn_interval", int(round(_value("food_spawn_interval"))))
	# `apply_environment_preset` 内部会重建营养/温度/氧气通道并调用 `apply_light_settings`，
	# 所以光照不需要单独再调一次。
	environment_manager.call("apply_environment_preset")
	var center: Vector2 = environment_manager.get("dish_center") as Vector2

	# 2) 物理边界与相机：三处都持有 dish_radius，必须同步，否则皿壁投影与视野框对不上。
	if organism_manager != null:
		organism_manager.set("dish_radius", radius)
		var cells: RefCounted = organism_manager.get("cells") as RefCounted
		if cells != null:
			cells.set("max_cell_capacity", capacity)
	if camera != null:
		camera.set("dish_radius", radius)
		_fit_camera(radius, center)

	# 3) 清空 + 投放：都走 CommandBus（唯一写入口），按入队顺序下一 tick 生效。
	if command_bus != null:
		command_bus.call("enqueue", {"type": "STERILIZE", "kind": "world"})
		for index in range(count):
			var angle: float = TAU * float(index) / float(count)
			var position: Vector2 = center + Vector2(cos(angle), sin(angle)) * ring
			command_bus.call("enqueue", {"type": "SPAWN", "position": position})

	var summary: String = "%s · R%.0f · 上限 %d · 投放 %d · 光照 %.2f×%.2f" % [
		_name_edit.text if _name_edit != null else "培养皿", radius, capacity, count,
		_value("light_intensity"), _value("light_range")]
	if _hint != null:
		_hint.text = "已开始：" + summary
	dish_started.emit(summary)
	visible = false

## 让整个皿刚好装进视口：半径翻倍时视野也跟着放大，否则大皿会溢到屏幕外、
## 小皿只占中间一小块 —— 两种情况下「大小差别」都看不出来。
func _fit_camera(radius: float, center: Vector2) -> void:
	if camera == null:
		return
	var viewport_rect: Rect2 = get_viewport_rect()
	var span: float = maxf(64.0, radius * 2.0 * 1.15)
	var fit: float = minf(viewport_rect.size.x / span, viewport_rect.size.y / span)
	var raw_minimum: Variant = camera.get("min_zoom")
	var raw_maximum: Variant = camera.get("max_zoom")
	var minimum: float = float(raw_minimum) if raw_minimum != null else 0.6
	var maximum: float = float(raw_maximum) if raw_maximum != null else 8.0
	var zoom_value: float = clampf(fit, minimum, maximum)
	camera.set("zoom", Vector2(zoom_value, zoom_value))
	camera.set("position", center)
	if camera.has_method("_clamp_position"):
		camera.call("_clamp_position")
