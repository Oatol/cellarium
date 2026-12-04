extends SceneTree
## v0.91.5：神经权重图的交互闸门。
##
## 64 条边只靠「点节点」选不到具体一条（14 个节点 = 14 个位置），所以加了连线命中
## 与弱连接过滤。这里直接给 `_gui_input` 喂合成点击，验证：
##   · 点连线中点 → 选中正确的 (layer, from, to)
##   · 点节点 → 仍然走节点选中，且清掉连线选中
##   · 点空白 → 取消连线选中
##   · 过滤：低于阈值的不画，但「选中那条」与「挂着选中节点的边」始终保留
##   · 点到线段距离：线上为 0，垂直偏移等于偏移量

const GRAPH_PATH: String = "res://scripts/ui/NeuralGraphView.gd"
const SIZE: Vector2 = Vector2(700, 400)

var _checks: int = 0
var _failures: int = 0

var _graph: Control = null
var _last_node: Array[int] = []
var _last_edge: Array[int] = []

func _initialize() -> void:
	await process_frame
	var script: Script = load(GRAPH_PATH) as Script
	_graph = script.new() as Control
	root.add_child(_graph)
	_graph.size = SIZE
	await process_frame

	# 权重：全部 0，只有「输入 2 → 隐层 1」= 1.5、「隐层 3 → 输出 4」= -1.2。
	var weights: PackedFloat32Array = PackedFloat32Array()
	weights.resize(64)
	weights.fill(0.0)
	weights[1 * 10 + 2] = 1.5
	weights[40 + 4 * 4 + 3] = -1.2
	_graph.call("set_weights", weights)
	_graph.connect("node_selected", func(c: int, i: int) -> void: _last_node = [c, i])
	_graph.connect("edge_selected", func(l: int, f: int, t: int) -> void: _last_edge = [l, f, t])

	# ── 1) 点连线中点 → 选中那条边 ──
	var from_a: Vector2 = _node_position(0, 2, 10)
	var to_a: Vector2 = _node_position(1, 1, 4)
	_last_edge = []
	_click((from_a + to_a) * 0.5)
	_check(_last_edge.size() == 3 and _last_edge[0] == 0 and _last_edge[1] == 2 and _last_edge[2] == 1,
		"clicking an edge midpoint must select (layer 0, input 2, hidden 1), got %s" % str(_last_edge))

	# ── 2) 点节点 → 节点选中，并清掉连线选中 ──
	_last_node = []
	_click(_node_position(1, 3, 4))
	_check(_last_node.size() == 2 and _last_node[0] == 1 and _last_node[1] == 3,
		"clicking a node must still select it, got %s" % str(_last_node))
	_check(int(_graph.get("selected_layer")) == -1,
		"selecting a node must clear the edge selection")

	# ── 3) 点空白 → 取消连线选中 ──
	_last_edge = []
	_click(Vector2(SIZE.x * 0.5, 4.0))
	_check(_last_edge.size() == 3 and _last_edge[0] == -1,
		"clicking empty space must clear the edge selection, got %s" % str(_last_edge))

	# ── 4) 过滤：低于阈值不画，选中那条例外 ──
	# 先清掉节点选中 —— 步骤 2 选中的 h3 会让它自己的出边一直可见（这是设计，
	# 否则你正在调的节点看不见自己连着谁）。
	_graph.call("set_selection", -1, -1)
	_graph.call("set_weight_threshold", 0.3)
	_check(bool(_graph.call("_edge_visible", 0, 2, 1, 1.5)), "strong edge must survive the filter")
	_check(not bool(_graph.call("_edge_visible", 0, 0, 0, 0.0)), "zero edge must be filtered out")
	_check(not bool(_graph.call("_edge_visible", 1, 3, 4, 0.1)),
		"weak edge (0.1) must be filtered out at threshold 0.3")
	_graph.call("set_edge_selection", 1, 3, 4)
	_check(bool(_graph.call("_edge_visible", 1, 3, 4, 0.1)),
		"the selected edge must stay visible even below the threshold")
	_graph.call("set_edge_selection", -1)
	_graph.call("set_selection", 2, 4)
	_check(bool(_graph.call("_edge_visible", 1, 3, 4, 0.1)),
		"edges attached to the selected node must stay visible")
	_graph.call("set_selection", -1, -1)

	# ── 5) 点到线段距离 ──
	var a: Vector2 = Vector2(0, 0)
	var b: Vector2 = Vector2(100, 0)
	_check(is_equal_approx(float(_graph.call("_distance_to_segment", Vector2(50, 0), a, b)), 0.0),
		"a point on the segment must have distance 0")
	_check(is_equal_approx(float(_graph.call("_distance_to_segment", Vector2(50, 7), a, b)), 7.0),
		"perpendicular distance must be 7")
	_check(is_equal_approx(float(_graph.call("_distance_to_segment", Vector2(-10, 0), a, b)), 10.0),
		"beyond the endpoint must clamp to the endpoint")

	print("NEURAL_GRAPH: checks=%d failures=%d" % [_checks, _failures])
	_graph.queue_free()
	quit(0 if _failures == 0 else 1)

func _node_position(column: int, index: int, count: int) -> Vector2:
	return Vector2(float(_graph.call("_column_x", column, SIZE)), float(_graph.call("_node_y", index, count, SIZE)))

func _click(at: Vector2) -> void:
	var event: InputEventMouseButton = InputEventMouseButton.new()
	event.button_index = MOUSE_BUTTON_LEFT
	event.pressed = true
	event.position = at
	_graph.call("_gui_input", event)

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("NEURAL_GRAPH: FAIL %s" % message)
