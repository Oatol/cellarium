extends SceneTree
## v0.53.0 闸门：基因组预览画布（GenomePreview.Canvas）的绘制必须落在画布内，
## 且细胞屏幕半径必须等于 world_radius × 视图缩放 —— 用来定位「细胞 canvas 尺寸截取不对」。
##
## 复现用户报告时的设置：基因模式 + 单模式光合带（与编辑器默认 M1 同构）。
## 只读：不写模拟状态，不截图，不动鼠标。
##
## 运行：Godot_v4.7.2-stable_win64_console.exe --headless --path <project> --script res://tools/PreviewExtentProbe.gd

const CANVAS_SIZE: Vector2 = Vector2(260.0, 160.0)
## 允许超出画布的像素（画布自身留白 12px，这里只要求不超出画布）。
const TOLERANCE_PX: float = 1.0

var _failures: int = 0
var _checks: int = 0

func _initialize() -> void:
	_run.call_deferred()

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		push_error("PreviewExtentProbe: " + message)

func _run() -> void:
	var scene: PackedScene = load("res://scenes/ui/GenomePreview.tscn") as PackedScene
	if scene == null:
		push_error("PreviewExtentProbe: GenomePreview.tscn missing")
		print("PreviewExtentProbe: checks=0 failures=1")
		quit(1)
		return
	var host: Control = Control.new()
	host.size = CANVAS_SIZE + Vector2(20.0, 90.0)
	root.add_child(host)
	var preview: Control = scene.instantiate() as Control
	host.add_child(preview)
	# 场景里 Canvas 用了全屏 anchors；先归零 anchors 再定尺寸，否则尺寸会被 _ready 覆盖。
	preview.set_anchors_preset(Control.PRESET_TOP_LEFT)
	preview.size = host.size
	await process_frame
	await process_frame

	var canvas: Control = preview.get_node_or_null("Margin/VBox/Canvas") as Control
	if canvas == null:
		push_error("PreviewExtentProbe: preview canvas missing")
		print("PreviewExtentProbe: checks=0 failures=1")
		quit(1)
		return
	# 固定画布尺寸，排除容器布局抖动对结论的影响。
	canvas.custom_minimum_size = CANVAS_SIZE
	canvas.size = CANVAS_SIZE
	await process_frame

	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var mode: Dictionary = genome_script.call("default_mode", 0)
	var draft: Dictionary = {
		"cell_type": int(mode.get("cell_type", 4)),
		"division_mass": 0.05,
		"max_divisions": 4,
		"make_glue": true,
		"split_ratio": 0.5,
		"cell_size": 1.0,
		"max_connections": 16,
	}
	preview.call("set_program", [], draft, true, [mode])
	await process_frame
	await process_frame

	var state: Dictionary = preview.get("_current_state") as Dictionary
	var cells: Array = state.get("cells", []) as Array
	print("PreviewExtentProbe: canvas_size=(%.1f,%.1f) cells=%d" % [canvas.size.x, canvas.size.y, cells.size()])
	_check(canvas.size.x > 1.0 and canvas.size.y > 1.0,
		"preview canvas must have a real size (got %.1fx%.1f)" % [canvas.size.x, canvas.size.y])
	_check(not cells.is_empty(), "preview must contain at least one cell")
	if cells.is_empty():
		print("PreviewExtentProbe: checks=%d failures=%d" % [_checks, _failures])
		quit(0 if _failures == 0 else 1)
		return

	# 用预览自己的变换复算屏幕位置与半径（_refresh_view_transform + _to_screen）。
	preview.call("_refresh_view_transform")
	var view_scale: float = float(preview.get("_view_scale"))
	var view_center: Vector2 = preview.get("_view_center")
	var zoom: float = float(preview.get("_zoom"))
	var rect: Rect2 = Rect2(Vector2.ZERO, canvas.size)
	print("PreviewExtentProbe: view_scale=%.3f zoom=%.2f center=(%.2f,%.2f)" % [
		view_scale, zoom, view_center.x, view_center.y])
	var worst_over: float = 0.0
	var min_scale: float = INF
	var max_scale: float = 0.0
	for item in cells:
		var cell: Dictionary = item as Dictionary
		var world_pos: Vector2 = cell.get("pos", Vector2.ZERO)
		var world_radius: float = float(cell.get("radius", 7.0))
		var screen_pos: Vector2 = canvas.size * 0.5 + (world_pos - view_center) * view_scale * zoom
		var screen_radius: float = world_radius * view_scale * zoom
		min_scale = minf(min_scale, screen_radius)
		max_scale = maxf(max_scale, screen_radius)
		var over_left: float = (rect.position.x - (screen_pos.x - screen_radius))
		var over_right: float = ((screen_pos.x + screen_radius) - rect.end.x)
		var over_top: float = (rect.position.y - (screen_pos.y - screen_radius))
		var over_bottom: float = ((screen_pos.y + screen_radius) - rect.end.y)
		worst_over = maxf(worst_over, maxf(maxf(over_left, over_right), maxf(over_top, over_bottom)))
		if screen_radius < 0.5:
			push_error("PreviewExtentProbe: cell radius collapsed to %.2f px" % screen_radius)
	print("PreviewExtentProbe: screen_radius min=%.2f max=%.2f worst_overflow=%.2f" % [
		min_scale, max_scale, worst_over])
	_check(worst_over <= TOLERANCE_PX,
		"cells must stay inside the preview canvas (worst overflow %.2f px)" % worst_over)
	# 适配语义：个体必须铺满画布（Cell Lab 预览就是这么框的），而不是缩在角落。
	var half: float = minf(canvas.size.x, canvas.size.y) * 0.5
	_check(max_scale >= half * 0.5,
		"organism must fill the preview canvas (max screen radius %.2f vs half %.2f)" % [max_scale, half])

	# v0.54.0：分裂预览指示器 = 「分裂面虚线 + 分裂轴箭头」，全部落在细胞圆内。
	# 旧实现把带编号的子代标记放在 ±(1-ratio)*2.14r，跑到细胞外面去了 —— 那正是
	# 用户红笔圈出的「①和②在移动」。这里逐 ratio 校验几何。
	var origin: Vector2 = Vector2(100.0, 80.0)
	var test_radius: float = 40.0
	for test_ratio in [0.5, 0.6, 0.75, 0.9]:
		var geometry: Dictionary = preview.call("split_indicator_geometry", origin,
			test_radius, Vector2.RIGHT, float(test_ratio))
		var a: Vector2 = geometry["plane_a"]
		var b: Vector2 = geometry["plane_b"]
		var tip: Vector2 = geometry["arrow_tip"]
		var offset: float = float(geometry["offset"])
		print("PreviewExtentProbe: ratio=%.2f offset=%.2f chord=(%.2f,%.2f)" % [
			test_ratio, offset, a.distance_to(origin), b.distance_to(origin)])
		# 弦的两个端点都在圆上（半径 r），说明虚线正好横跨细胞。
		_check(absf(a.distance_to(origin) - test_radius) <= 0.01,
			"split plane endpoint must lie on the membrane (r=%.3f vs %.3f)" % [
				a.distance_to(origin), test_radius])
		_check(absf(b.distance_to(origin) - test_radius) <= 0.01,
			"split plane endpoint must lie on the membrane (r=%.3f vs %.3f)" % [
				b.distance_to(origin), test_radius])
		# 偏移量与质量比一一对应，且比例 0.5 时必须过圆心。
		_check(absf(offset - test_radius * (2.0 * float(test_ratio) - 1.0)) <= 0.01,
			"split plane offset must encode the mass ratio (offset=%.3f ratio=%.2f)" % [offset, test_ratio])
		# 箭头尖在膜内侧，不得跑到细胞外。
		_check(tip.distance_to(origin) <= test_radius,
			"split arrow must stay inside the cell (%.2f > %.2f)" % [tip.distance_to(origin), test_radius])

	print("PreviewExtentProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)
