extends SceneTree
## v0.91.3：小地图交互闸门。
##
## 之前 `Minimap` 的 `../Camera2D` / `../Simulation/OrganismManager` 是从 `UI/` 下解析的，
## 两个路径都不存在 → `camera == null`，而**点击跳转与滚轮缩放都靠 camera**，
## 于是整段静默跳过（拖动/关闭走 PanelChrome，不受影响，所以只有那两个是坏的）。
## 这里直接给 `_on_canvas_input` 喂合成事件，验证相机真的动了。

const DT: float = 1.0 / 60.0
const MAIN_SCENE: String = "res://scenes/main.tscn"

var _checks: int = 0
var _failures: int = 0

func _initialize() -> void:
	await process_frame
	var scene: Node = (load(MAIN_SCENE) as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame
	await process_frame

	var minimap: Node = scene.get_node_or_null("UI/Minimap")
	var camera: Node = scene.get_node_or_null("Camera2D")
	_check(minimap != null, "main scene must contain UI/Minimap")
	_check(camera != null, "main scene must contain Camera2D")
	if minimap == null or camera == null:
		_finish(scene)
		return

	# 节点解析：相机与个体管理器都必须拿到（null 时点击/滚轮会被静默跳过）。
	_check(minimap.get("camera") != null, "minimap must resolve the Camera2D")
	_check(minimap.get("organism_manager") != null, "minimap must resolve the OrganismManager")
	if minimap.get("camera") == null:
		_finish(scene)
		return

	var canvas: Control = minimap.get("_canvas") as Control
	_check(canvas != null, "minimap must build its canvas")
	if canvas == null:
		_finish(scene)
		return
	_check(canvas.size.x > 40.0 and canvas.size.y > 40.0,
		"minimap canvas must have a real size (got %s)" % str(canvas.size))

	# ── 1) 点击跳转：点画布右侧 → 相机 x 必须明显增大 ──
	var dish_center: Vector2 = camera.get("dish_center") as Vector2
	camera.set("position", dish_center)
	var before: Vector2 = camera.get("position") as Vector2
	var click_point: Vector2 = Vector2(canvas.size.x * 0.85, canvas.size.y * 0.5)
	minimap.call("_on_canvas_input", _button(click_point, MOUSE_BUTTON_LEFT))
	var after: Vector2 = camera.get("position") as Vector2
	_check(after.x > before.x + 20.0,
		"clicking the right side of the minimap must move the camera right (%.1f -> %.1f)" % [before.x, after.x])

	# ── 1b) 按住拖动：按下后把光标往右拖，相机必须继续右移 ──
	camera.set("position", dish_center)
	var drag_start: Vector2 = Vector2(canvas.size.x * 0.5, canvas.size.y * 0.5)
	var press: InputEventMouseButton = _button(drag_start, MOUSE_BUTTON_LEFT)
	minimap.call("_on_canvas_input", press)
	var after_press: Vector2 = camera.get("position") as Vector2
	minimap.call("_on_canvas_input", _motion(drag_start + Vector2(canvas.size.x * 0.35, 0.0)))
	var after_drag: Vector2 = camera.get("position") as Vector2
	_check(after_drag.x > after_press.x + 20.0,
		"dragging inside the minimap must keep panning the camera (%.1f -> %.1f)" % [after_press.x, after_drag.x])
	# 松手后继续移动鼠标不应再带动相机。
	var release: InputEventMouseButton = _button(drag_start + Vector2(canvas.size.x * 0.35, 0.0), MOUSE_BUTTON_LEFT)
	release.pressed = false
	minimap.call("_on_canvas_input", release)
	var after_release: Vector2 = camera.get("position") as Vector2
	minimap.call("_on_canvas_input", _motion(drag_start))
	var after_release_move: Vector2 = camera.get("position") as Vector2
	_check(after_release_move.distance_to(after_release) < 0.5,
		"moving the mouse after release must not pan the camera")

	# ── 2) 滚轮缩放：上滚必须放大 ──
	var zoom_before: float = (camera.get("zoom") as Vector2).x
	minimap.call("_on_canvas_input", _button(Vector2(canvas.size.x * 0.5, canvas.size.y * 0.5), MOUSE_BUTTON_WHEEL_UP))
	var zoom_after: float = (camera.get("zoom") as Vector2).x
	_check(zoom_after > zoom_before + 0.001,
		"wheel up on the minimap must zoom in (%.3f -> %.3f)" % [zoom_before, zoom_after])
	minimap.call("_on_canvas_input", _button(Vector2(canvas.size.x * 0.5, canvas.size.y * 0.5), MOUSE_BUTTON_WHEEL_DOWN))
	var zoom_back: float = (camera.get("zoom") as Vector2).x
	_check(zoom_back < zoom_after - 0.001,
		"wheel down on the minimap must zoom out (%.3f -> %.3f)" % [zoom_after, zoom_back])

	# ── 2b) 皿尺寸变化后，比例映射必须跟着重算 ──
	# 新建培养皿把 dish_radius 改成 480 时，小地图原来只在 `_ready` 解析一次 240，
	# 细胞位置整体缩在中心、和主视图对不上。
	var environment: Node = scene.get_node_or_null("Simulation/EnvironmentManager")
	_check(environment != null, "main scene must contain EnvironmentManager")
	if environment != null:
		var original_radius: float = float(environment.get("dish_radius"))
		environment.set("dish_radius", 480.0)
		minimap.call("sync_dish_from_manager")
		_check(is_equal_approx(float(minimap.get("_dish_radius")), 480.0),
			"minimap must follow dish_radius changes (got %.1f, expected 480)" % float(minimap.get("_dish_radius")))
		environment.set("dish_radius", original_radius)
		minimap.call("sync_dish_from_manager")

	# ── 3) 视野框必须随 zoom 变化 ──
	# 用 4× / 8×：1920 宽的视口在 2× 时可见世界宽 960 单位、已大于整个皿（480），
	# 视野框被钳到满宽，2× 与 4× 会算出同一个值（不是 bug，是「已经看全了」）。
	camera.set("zoom", Vector2(4.0, 4.0))
	var wide: Rect2 = minimap.call("_view_rect", Vector2(100, 100), 96.0) as Rect2
	camera.set("zoom", Vector2(8.0, 8.0))
	var narrow: Rect2 = minimap.call("_view_rect", Vector2(100, 100), 96.0) as Rect2
	_check(narrow.size.x < wide.size.x - 1.0,
		"view rect must shrink when zooming in (%.1f -> %.1f)" % [wide.size.x, narrow.size.x])

	_finish(scene)

func _motion(at: Vector2) -> InputEventMouseMotion:
	var event: InputEventMouseMotion = InputEventMouseMotion.new()
	event.position = at
	return event

func _button(at: Vector2, index: int) -> InputEventMouseButton:
	var event: InputEventMouseButton = InputEventMouseButton.new()
	event.button_index = index
	event.pressed = true
	event.position = at
	return event

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("MINIMAP_INPUT: FAIL %s" % message)

func _finish(scene: Node) -> void:
	print("MINIMAP_INPUT: checks=%d failures=%d" % [_checks, _failures])
	scene.queue_free()
	quit(0 if _failures == 0 else 1)
