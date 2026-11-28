extends SceneTree
## v0.53.0 闸门：细胞 quad 的「canvas 尺寸」必须等于物理直径，且横竖一致。
##
## 背景：v0.52.0 起细胞由 MultiMesh + fragment shader 绘制，每个实例是一个
## 单位 quad，实例变换按 `2r` 缩放。若 `radii` 取值、quad 缩放或 shader 里的
## `p = (UV-0.5)*2` 三者任一不一致，细胞就会横向拉长 / 被裁掉一截 ——
## 这正是「细胞 canvas 尺寸截取不对」的可见形态。
##
## 本探针不截图、不动鼠标：渲染后回读视口像素，沿过细胞中心的水平线与垂直线
## 各扫一遍，量出实际绘制范围，与物理直径逐轴比对。
##
## 运行（需要真实窗口，GPU 回读）：
##   Godot_v4.7.2-stable_win64_console.exe --path <project> --script res://tools/CellExtentProbe.gd

const CELL_POS: Vector2 = Vector2(250.0, 250.0)
## 远离细胞的参照点（仍在皿内），用于取「背景色」。
const BACKGROUND_PROBE: Vector2 = Vector2(250.0, 320.0)
## 允许的像素误差：抗锯齿 + 轮廓 1~2px。
const TOLERANCE_PX: float = 3.5
## 轮廓描边以物理边界为中心，外沿会越出半径 `outline_width + aa`（≈0.16r）。
## 这是有意的（Cell Lab 的膜也有描边），只禁止明显超出这一圈的溢出。
const OUTLINE_ALLOWANCE: float = 0.22

var _failures: int = 0
var _checks: int = 0

func _initialize() -> void:
	_run.call_deferred()

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		push_error("CellExtentProbe: " + message)

func _run() -> void:
	var scene: PackedScene = load("res://scenes/main.tscn") as PackedScene
	if scene == null:
		push_error("CellExtentProbe: main.tscn missing")
		print("CellExtentProbe: checks=0 failures=1")
		quit(1)
		return
	var instance: Node = scene.instantiate()
	instance.set("create_demo_organism", false)
	root.add_child(instance)
	await process_frame
	await process_frame

	var bus: Node = instance.get_node_or_null("Simulation/CommandBus")
	var tick_core: Node = instance.get_node_or_null("Simulation/TickCore")
	var manager: Node = instance.get_node_or_null("Simulation/OrganismManager")
	var membrane: Node = instance.get_node_or_null("DishView/CellMembrane")
	if bus == null or tick_core == null or manager == null or membrane == null:
		push_error("CellExtentProbe: scene nodes missing")
		print("CellExtentProbe: checks=0 failures=1")
		quit(1)
		return

	tick_core.set("running", false)
	bus.call("enqueue", {"type": "SPAWN", "position": CELL_POS, "delta": Vector2.ZERO, "kind": "world"})
	bus.call("execute_tick_commands", 1)
	await process_frame

	var cells: RefCounted = manager.get("cells") as RefCounted
	var radius: float = maxf(1.0, float(manager.get("cell_radius")))
	var alive: PackedByteArray = cells.get("cell_alive")
	var cell_index: int = -1
	for i in range(alive.size()):
		if alive[i] != 0:
			cell_index = i
			break
	if cell_index < 0:
		push_error("CellExtentProbe: SPAWN did not create a cell")
		print("CellExtentProbe: checks=0 failures=1")
		quit(1)
		return
	var scales: PackedFloat32Array = cells.get("cell_radius_scale")
	var scale_value: float = 1.0
	if cell_index < scales.size():
		scale_value = float(scales[cell_index])
	var expected_radius: float = radius * scale_value
	print("CellExtentProbe: cell=%d radius=%.2f scale=%.3f expected=%.2f" % [
		cell_index, radius, scale_value, expected_radius])

	membrane.call("mark_dirty")
	await process_frame
	await RenderingServer.frame_post_draw
	await process_frame
	await RenderingServer.frame_post_draw

	var captured: Image = root.get_texture().get_image()
	if captured == null:
		push_error("CellExtentProbe: viewport readback failed")
		print("CellExtentProbe: checks=0 failures=1")
		quit(1)
		return

	var canvas: Transform2D = root.get_canvas_transform()
	var center_px: Vector2 = canvas * CELL_POS
	var px_per_unit: float = absf(canvas.x.x)
	var expected_px: float = expected_radius * px_per_unit
	var background: Color = _sample(captured, canvas * BACKGROUND_PROBE)
	print("CellExtentProbe: center_px=(%.1f,%.1f) px_per_unit=%.2f expected_px=%.2f bg=(%.3f,%.3f,%.3f)" % [
		center_px.x, center_px.y, px_per_unit, expected_px, background.r, background.g, background.b])

	var horizontal: Vector2 = _measure_run(captured, center_px, Vector2.RIGHT, background)
	var vertical: Vector2 = _measure_run(captured, center_px, Vector2.DOWN, background)
	# v0.54.0：45° 方向。轮廓外沿原本被 quad 直边裁掉时，0° 读到的是「直边」
	# （= 半径），45° 读到的是「圆弧」（> 半径），于是细胞呈八边形。两者必须相等。
	var diagonal: Vector2 = _measure_run(captured, center_px, Vector2(0.70710678, 0.70710678), background)
	var half_h: float = horizontal.x
	var half_v: float = vertical.x
	var half_d: float = diagonal.x
	print("CellExtentProbe: half_width=%.2f half_height=%.2f half_diagonal=%.2f (ratio=%.3f)" % [
		half_h, half_v, half_d, half_h / maxf(half_v, 0.001)])

	_check(half_h > 0.5 and half_v > 0.5, "cell must be drawn (half_width=%.2f half_height=%.2f)" % [half_h, half_v])
	_check(absf(half_h - expected_px) <= TOLERANCE_PX,
		"horizontal extent must equal physical radius (measured=%.2f expected=%.2f)" % [half_h, expected_px])
	_check(absf(half_v - expected_px) <= TOLERANCE_PX,
		"vertical extent must equal physical radius (measured=%.2f expected=%.2f)" % [half_v, expected_px])
	# 各向异性即「横向长条」：两轴半径比必须接近 1。
	_check(absf(half_h - half_v) <= 2.0,
		"cell must not be stretched anisotropically (half_width=%.2f half_height=%.2f)" % [half_h, half_v])
	# 圆形不变式：0° 与 45° 的外沿必须一样远。被正方形 quad 裁掉的细胞在这里必然失败。
	_check(absf(half_d - half_h) <= 1.5 and absf(half_d - half_v) <= 1.5,
		"cell must be round, not clipped by the quad (h=%.2f v=%.2f diag=%.2f)" % [half_h, half_v, half_d])
	# 不得有内容画到「直径 + 轮廓外沿」之外（quad 被裁或阴影溢出）。
	# 轮廓带宽 = outline_width + aa，视觉上允许越出物理半径这一圈（Cell Lab 同样有描边）。
	var outer_limit: float = expected_px * (1.0 + OUTLINE_ALLOWANCE) + TOLERANCE_PX
	var outer_h: float = horizontal.y
	var outer_v: float = vertical.y
	print("CellExtentProbe: outer_width=%.2f outer_height=%.2f limit=%.2f" % [outer_h, outer_v, outer_limit])
	_check(outer_h <= outer_limit,
		"nothing may be drawn far beyond the cell diameter (outer=%.2f limit=%.2f)" % [outer_h, outer_limit])
	_check(outer_v <= outer_limit,
		"nothing may be drawn far beyond the cell diameter vertically (outer=%.2f limit=%.2f)" % [outer_v, outer_limit])

	print("CellExtentProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(0 if _failures == 0 else 1)

## 从中心沿 axis 双向扫描，返回 (内层半宽, 外层半宽)。
## 内层 = 连续「与背景不同」的半径；外层 = 越过缝隙后仍有内容的最远半径。
func _measure_run(image: Image, center: Vector2, axis: Vector2, background: Color) -> Vector2:
	var inner: float = 0.0
	var outer: float = 0.0
	for direction in [1.0, -1.0]:
		var step: int = 0
		var gap: int = 0
		var reach: float = 0.0
		var contiguous: float = 0.0
		var broke: bool = false
		while step < 400:
			step += 1
			var point: Vector2 = center + axis * float(step) * direction
			if point.x < 0.0 or point.y < 0.0 or point.x >= image.get_width() or point.y >= image.get_height():
				break
			var color: Color = image.get_pixel(int(point.x), int(point.y))
			var difference: float = absf(color.r - background.r) + absf(color.g - background.g) \
				+ absf(color.b - background.b) + absf(color.a - background.a)
			if difference > 0.06:
				reach = float(step)
				if not broke:
					contiguous = float(step)
				gap = 0
			else:
				gap += 1
				if not broke and gap >= 2:
					broke = true
			if broke and gap > 6:
				break
		inner = maxf(inner, contiguous)
		outer = maxf(outer, reach)
	return Vector2(inner, outer)

func _sample(image: Image, point: Vector2) -> Color:
	var x: int = clampi(int(point.x), 0, image.get_width() - 1)
	var y: int = clampi(int(point.y), 0, image.get_height() - 1)
	return image.get_pixel(x, y)
