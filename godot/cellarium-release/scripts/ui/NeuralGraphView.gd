extends Control
## v0.69.0：神经网络权重可视化。三列节点（10 输入 → 4 隐层 → 6 输出）+ 连线，
## 连线粗细表示 |权重|、颜色表示正负。点击节点发出 `node_selected`，
## 由 DevEditorPanel 展开该节点的参数滑块。
##
## 呈现方式参考 Alien：**先看图，再点节点调参数**，而不是一上来铺 64 个滑块。

signal node_selected(column: int, index: int)

const INPUT_COUNT: int = 10
const HIDDEN_COUNT: int = 4
const OUTPUT_COUNT: int = 6
const WEIGHT_COUNT: int = INPUT_COUNT * HIDDEN_COUNT + HIDDEN_COUNT * OUTPUT_COUNT

const INPUT_NAMES: Array[String] = [
	"营养", "温度", "氧气", "光照", "信号", "同类", "异类", "能量", "营养梯度", "信号梯度"]
const OUTPUT_NAMES: Array[String] = ["前进", "转向", "攻击", "吞噬", "分泌", "静止"]

const COLOR_POSITIVE: Color = Color(0.36, 0.88, 0.75, 0.85)
const COLOR_NEGATIVE: Color = Color(0.95, 0.45, 0.45, 0.85)
const COLOR_NODE: Color = Color(0.24, 0.28, 0.33)
const COLOR_NODE_SELECTED: Color = Color(0.36, 0.88, 0.75)
const COLOR_LABEL: Color = Color(0.78, 0.82, 0.86)
const NODE_RADIUS: float = 7.0

var weights: PackedFloat32Array = PackedFloat32Array()
var selected_column: int = 1
var selected_index: int = 0

func _ready() -> void:
	custom_minimum_size = Vector2(0, 260)
	mouse_filter = Control.MOUSE_FILTER_STOP
	tooltip_text = "点击节点查看/编辑它的权重"

func set_weights(source: PackedFloat32Array) -> void:
	weights = source
	queue_redraw()

func set_selection(column: int, index: int) -> void:
	selected_column = column
	selected_index = index
	queue_redraw()

func _weight(index: int) -> float:
	return float(weights[index]) if index >= 0 and index < weights.size() else 0.0

func _column_x(column: int, size_value: Vector2) -> float:
	match column:
		0: return size_value.x * 0.14
		1: return size_value.x * 0.50
		_: return size_value.x * 0.86

func _node_y(index: int, count: int, size_value: Vector2) -> float:
	var top: float = 22.0
	var bottom: float = size_value.y - 22.0
	if count <= 1:
		return (top + bottom) * 0.5
	return top + (bottom - top) * float(index) / float(count - 1)

func _node_count(column: int) -> int:
	match column:
		0: return INPUT_COUNT
		1: return HIDDEN_COUNT
		_: return OUTPUT_COUNT

func _draw() -> void:
	var size_value: Vector2 = size
	if size_value.x < 40.0 or size_value.y < 40.0:
		return
	# 连线先画，节点压在上面。
	for h in range(HIDDEN_COUNT):
		var to: Vector2 = Vector2(_column_x(1, size_value), _node_y(h, HIDDEN_COUNT, size_value))
		for i in range(INPUT_COUNT):
			var from: Vector2 = Vector2(_column_x(0, size_value), _node_y(i, INPUT_COUNT, size_value))
			_draw_edge(from, to, _weight(h * INPUT_COUNT + i))
	for o in range(OUTPUT_COUNT):
		var to: Vector2 = Vector2(_column_x(2, size_value), _node_y(o, OUTPUT_COUNT, size_value))
		for h in range(HIDDEN_COUNT):
			var from: Vector2 = Vector2(_column_x(1, size_value), _node_y(h, HIDDEN_COUNT, size_value))
			_draw_edge(from, to, _weight(HIDDEN_COUNT * INPUT_COUNT + o * HIDDEN_COUNT + h))
	# 节点与标签。
	for column in range(3):
		var count: int = _node_count(column)
		for index in range(count):
			var position: Vector2 = Vector2(_column_x(column, size_value), _node_y(index, count, size_value))
			var selected: bool = column == selected_column and index == selected_index
			draw_circle(position, NODE_RADIUS + (2.0 if selected else 0.0),
				COLOR_NODE_SELECTED if selected else COLOR_NODE)
			var label: String = ""
			if column == 0:
				label = "%d %s" % [index, INPUT_NAMES[index]]
			elif column == 1:
				label = "h%d" % index
			else:
				label = OUTPUT_NAMES[index]
			var font: Font = ThemeDB.fallback_font
			var font_size: int = 10
			var text_size: Vector2 = font.get_string_size(label, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size)
			var text_position: Vector2 = position + Vector2(-NODE_RADIUS - 4.0 - text_size.x, 4.0) if column != 2 else position + Vector2(NODE_RADIUS + 4.0, 4.0)
			draw_string(font, text_position, label, HORIZONTAL_ALIGNMENT_LEFT, -1, font_size, COLOR_LABEL)

func _draw_edge(from: Vector2, to: Vector2, weight: float) -> void:
	if absf(weight) < 0.02:
		return
	var color: Color = COLOR_POSITIVE if weight > 0.0 else COLOR_NEGATIVE
	color.a = clampf(0.25 + absf(weight) * 0.75, 0.0, 1.0)
	draw_line(from, to, color, clampf(absf(weight) * 2.5, 0.6, 4.0), true)

func _gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var mouse: InputEventMouseButton = event as InputEventMouseButton
	if not mouse.pressed or mouse.button_index != MOUSE_BUTTON_LEFT:
		return
	var size_value: Vector2 = size
	for column in range(3):
		var count: int = _node_count(column)
		for index in range(count):
			var position: Vector2 = Vector2(_column_x(column, size_value), _node_y(index, count, size_value))
			if position.distance_to(mouse.position) <= NODE_RADIUS + 6.0:
				selected_column = column
				selected_index = index
				queue_redraw()
				node_selected.emit(column, index)
				accept_event()
				return
