extends Control
## v0.69.0：神经网络权重可视化。三列节点（10 输入 → 4 隐层 → 6 输出）+ 连线，
## 连线粗细表示 |权重|、颜色表示正负。点击节点发出 `node_selected`，
## 由 DevEditorPanel 展开该节点的参数滑块。
##
## v0.91.5：**连线本身可点选**（64 条边，只点节点只能覆盖 14 个位置），并支持
## `|w| > 阈值` 的弱连接过滤 —— 缩到 300 多像素高时 64 条线会糊成一片。
## 呈现方式参考 Alien：**先看图，再点节点/连线调参数**，而不是一上来铺 64 个滑块。

signal node_selected(column: int, index: int)
## 选中单条连线。`layer` 0 = 输入→隐层（from = 输入, to = 隐层），
## 1 = 隐层→输出（from = 隐层, to = 输出）；`layer < 0` 表示取消选中。
signal edge_selected(layer: int, from_index: int, to_index: int)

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
const COLOR_EDGE_SELECTED: Color = Color(1.0, 1.0, 1.0, 1.0)
const NODE_RADIUS: float = 7.0
## 连线命中半径（像素）。比线宽大得多 —— 细线要能点中。
const EDGE_HIT_RADIUS: float = 6.0

var weights: PackedFloat32Array = PackedFloat32Array()
var selected_column: int = 1
var selected_index: int = 0
## 单条连线的选中状态（layer < 0 = 未选中）。与节点选中互斥。
var selected_layer: int = -1
var selected_from: int = 0
var selected_to: int = 0
## 弱连接过滤阈值：|w| 低于它的连线不画（0 = 全画）。
var weight_threshold: float = 0.0

func _ready() -> void:
	custom_minimum_size = Vector2(0, 260)
	mouse_filter = Control.MOUSE_FILTER_STOP
	tooltip_text = "点节点看它的一组权重；点连线单独调一条权重"

func set_weights(source: PackedFloat32Array) -> void:
	weights = source
	queue_redraw()

func set_selection(column: int, index: int) -> void:
	selected_column = column
	selected_index = index
	queue_redraw()

## 选中一条连线（layer < 0 取消）。会同时清掉节点高亮，避免两套高亮打架。
func set_edge_selection(layer: int, from_index: int = 0, to_index: int = 0) -> void:
	selected_layer = layer
	selected_from = from_index
	selected_to = to_index
	if layer >= 0:
		selected_column = -1
		selected_index = -1
	queue_redraw()

func set_weight_threshold(value: float) -> void:
	weight_threshold = maxf(0.0, value)
	queue_redraw()

func _weight(index: int) -> float:
	return float(weights[index]) if index >= 0 and index < weights.size() else 0.0

## layer 0：输入 from → 隐层 to；layer 1：隐层 from → 输出 to。
func _edge_weight(layer: int, from_index: int, to_index: int) -> float:
	if layer == 0:
		return _weight(to_index * INPUT_COUNT + from_index)
	return _weight(HIDDEN_COUNT * INPUT_COUNT + to_index * HIDDEN_COUNT + from_index)

## 这条边是否要画：过阈值、或就是选中那条、或挂着当前选中的节点。
func _edge_visible(layer: int, from_index: int, to_index: int, weight: float) -> bool:
	if layer == selected_layer and from_index == selected_from and to_index == selected_to:
		return true
	if selected_column == 0 and layer == 0 and from_index == selected_index:
		return true
	if selected_column == 1 and ((layer == 0 and to_index == selected_index) or (layer == 1 and from_index == selected_index)):
		return true
	if selected_column == 2 and layer == 1 and to_index == selected_index:
		return true
	return absf(weight) >= weight_threshold and absf(weight) >= 0.02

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
			var weight: float = _weight(h * INPUT_COUNT + i)
			if _edge_visible(0, i, h, weight):
				_draw_edge(from, to, weight, 0 == selected_layer and i == selected_from and h == selected_to)
	for o in range(OUTPUT_COUNT):
		var to: Vector2 = Vector2(_column_x(2, size_value), _node_y(o, OUTPUT_COUNT, size_value))
		for h in range(HIDDEN_COUNT):
			var from: Vector2 = Vector2(_column_x(1, size_value), _node_y(h, HIDDEN_COUNT, size_value))
			var weight: float = _weight(HIDDEN_COUNT * INPUT_COUNT + o * HIDDEN_COUNT + h)
			if _edge_visible(1, h, o, weight):
				_draw_edge(from, to, weight, 1 == selected_layer and h == selected_from and o == selected_to)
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

func _draw_edge(from: Vector2, to: Vector2, weight: float, selected: bool = false) -> void:
	if selected:
		# 选中那条永远画成白色加粗，且不受阈值影响 —— 否则调完一个 0.28 的权重它
		# 立刻被过滤掉，就找不到自己刚改的是哪根。
		draw_line(from, to, COLOR_EDGE_SELECTED, 3.0, true)
		return
	var color: Color = COLOR_POSITIVE if weight > 0.0 else COLOR_NEGATIVE
	color.a = clampf(0.25 + absf(weight) * 0.75, 0.0, 1.0)
	draw_line(from, to, color, clampf(absf(weight) * 2.5, 0.6, 4.0), true)

## 点到线段的距离（命中判定用）。直线绘制，所以用线段而不是贝塞尔采样。
static func _distance_to_segment(point: Vector2, a: Vector2, b: Vector2) -> float:
	var ab: Vector2 = b - a
	var length_sq: float = ab.length_squared()
	if length_sq <= 0.0001:
		return point.distance_to(a)
	var t: float = clampf((point - a).dot(ab) / length_sq, 0.0, 1.0)
	return point.distance_to(a + ab * t)

func _gui_input(event: InputEvent) -> void:
	if not (event is InputEventMouseButton):
		return
	var mouse: InputEventMouseButton = event as InputEventMouseButton
	if not mouse.pressed or mouse.button_index != MOUSE_BUTTON_LEFT:
		return
	var size_value: Vector2 = size
	# 节点优先：点半径内算节点（节点压在连线上，顺序必须一致）。
	for column in range(3):
		var count: int = _node_count(column)
		for index in range(count):
			var position: Vector2 = Vector2(_column_x(column, size_value), _node_y(index, count, size_value))
			if position.distance_to(mouse.position) <= NODE_RADIUS + 6.0:
				selected_layer = -1
				selected_column = column
				selected_index = index
				queue_redraw()
				node_selected.emit(column, index)
				accept_event()
				return
	# 再看连线：取距离最近且在命中半径内的一条（交点处会有多条候选）。
	var best_distance: float = EDGE_HIT_RADIUS
	var best_layer: int = -1
	var best_from: int = 0
	var best_to: int = 0
	for h in range(HIDDEN_COUNT):
		var to: Vector2 = Vector2(_column_x(1, size_value), _node_y(h, HIDDEN_COUNT, size_value))
		for i in range(INPUT_COUNT):
			var weight: float = _edge_weight(0, i, h)
			if not _edge_visible(0, i, h, weight):
				continue
			var from: Vector2 = Vector2(_column_x(0, size_value), _node_y(i, INPUT_COUNT, size_value))
			var distance: float = _distance_to_segment(mouse.position, from, to)
			if distance < best_distance:
				best_distance = distance
				best_layer = 0
				best_from = i
				best_to = h
	for o in range(OUTPUT_COUNT):
		var to: Vector2 = Vector2(_column_x(2, size_value), _node_y(o, OUTPUT_COUNT, size_value))
		for h in range(HIDDEN_COUNT):
			var weight: float = _edge_weight(1, h, o)
			if not _edge_visible(1, h, o, weight):
				continue
			var from: Vector2 = Vector2(_column_x(1, size_value), _node_y(h, HIDDEN_COUNT, size_value))
			var distance: float = _distance_to_segment(mouse.position, from, to)
			if distance < best_distance:
				best_distance = distance
				best_layer = 1
				best_from = h
				best_to = o
	if best_layer >= 0:
		set_edge_selection(best_layer, best_from, best_to)
		edge_selected.emit(best_layer, best_from, best_to)
	else:
		# 点空白处：取消连线选中（回到「按节点看一组权重」）。
		set_edge_selection(-1)
		edge_selected.emit(-1, 0, 0)
	accept_event()
