extends SceneTree
## v0.92.0：创建培养皿闸门。
##
## 验的是「表单 → 世界」这条链真的通：参数写进 EnvironmentManager / OrganismManager /
## CameraController，清空与投放经 CommandBus 生效。
## 只验数值与数量，不验布局（headless 不渲染）。

const MAIN_SCENE: String = "res://scenes/main.tscn"
const TARGET_RADIUS: float = 300.0
## 容量滑块步长是 100，取整百 —— 否则赋值会被吸附（探针测的是「写进去了没」，不是滑块吸附）
const TARGET_CAPACITY: int = 1200
const TARGET_SPAWN: int = 3

var _checks: int = 0
var _failures: int = 0

func _initialize() -> void:
	await process_frame
	var scene: Node = (load(MAIN_SCENE) as PackedScene).instantiate()
	root.add_child(scene)
	await process_frame
	await process_frame

	var panel: Node = scene.get_node_or_null("UI/HUD/NewDishPanel")
	var environment: Node = scene.get_node_or_null("Simulation/EnvironmentManager")
	var manager: Node = scene.get_node_or_null("Simulation/OrganismManager")
	var camera: Node = scene.get_node_or_null("Camera2D")
	_check(panel != null, "main scene must contain UI/HUD/NewDishPanel")
	_check(environment != null and manager != null and camera != null,
		"main scene must contain environment / organism manager / camera")
	if panel == null or environment == null or manager == null or camera == null:
		_finish(scene)
		return

	# 先放两个细胞，验证「开始」确实会先清空。
	manager.call("register_zygote", 1, 0, -1, _default_genome(), Vector2(250, 250), 0.8, 0)
	manager.call("register_zygote", 2, 0, -1, _default_genome(), Vector2(260, 250), 0.8, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	_check(int(cells.call("alive_count")) >= 2, "probe must start with at least 2 cells")

	# 改表单 → 开始。
	panel.set("_sliders", panel.get("_sliders"))
	_set_slider(panel, "dish_radius", TARGET_RADIUS)
	_set_slider(panel, "max_cell_capacity", float(TARGET_CAPACITY))
	_set_slider(panel, "spawn_count", float(TARGET_SPAWN))
	panel.call("_on_start_pressed")

	_check(is_equal_approx(float(environment.get("dish_radius")), TARGET_RADIUS),
		"environment dish_radius must be applied (got %.1f)" % float(environment.get("dish_radius")))
	_check(is_equal_approx(float(manager.get("dish_radius")), TARGET_RADIUS),
		"organism manager dish_radius must follow (got %.1f)" % float(manager.get("dish_radius")))
	_check(is_equal_approx(float(camera.get("dish_radius")), TARGET_RADIUS),
		"camera dish_radius must follow (got %.1f)" % float(camera.get("dish_radius")))
	_check(int(cells.get("max_cell_capacity")) == TARGET_CAPACITY,
		"cell capacity must be applied (got %d)" % int(cells.get("max_cell_capacity")))

	# v0.95.0：皿尺寸必须真的传下去 —— 物理边界 / 画出来的皿 / 场网格三处都要跟。
	# 此前 DishLayer 半径写死 240、场网格只在 configure 时定半径，改了 dish_radius 只有
	# 物理知道，观感就是「120 和 480 看着差不多」。
	var dish_layer: Node = scene.get_node_or_null("DishView/DishFill")
	var field: RefCounted = environment.get("field") as RefCounted
	# 命令下一 tick 生效：多等几帧让 TickCore 冲刷队列（也让 DishLayer 的 _process 跑到）。
	for _frame in range(12):
		await process_frame
	if dish_layer != null:
		_check(is_equal_approx(float(dish_layer.get("radius")), TARGET_RADIUS),
			"drawn dish radius must follow dish_radius (got %.1f, expected %.1f)" % [
				float(dish_layer.get("radius")), TARGET_RADIUS])
	if field != null:
		_check(is_equal_approx(float(field.get("radius")), TARGET_RADIUS),
			"field grid radius must follow dish_radius (got %.1f)" % float(field.get("radius")))
	var fit_span: float = TARGET_RADIUS * 2.0 * 1.15
	var expected_zoom: float = minf(get_root().get_visible_rect().size.x / fit_span,
		get_root().get_visible_rect().size.y / fit_span)
	_check(absf((camera.get("zoom") as Vector2).x - expected_zoom) < 0.05,
		"camera must refit to the new dish (zoom %.2f, expected %.2f)" % [
			(camera.get("zoom") as Vector2).x, expected_zoom])
	var alive: int = int(cells.call("alive_count"))
	_check(alive == TARGET_SPAWN,
		"starting a dish must clear then spawn exactly %d cells (got %d)" % [TARGET_SPAWN, alive])

	_finish(scene)

func _set_slider(panel: Node, key: String, value: float) -> void:
	var sliders: Dictionary = panel.get("_sliders") as Dictionary
	var slider: HSlider = sliders.get(key) as HSlider
	if slider == null:
		_check(false, "form must contain a slider for '%s'" % key)
		return
	slider.value = value

func _default_genome() -> RefCounted:
	var script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var genome: RefCounted = script.new() as RefCounted
	var constants: Dictionary = script.get_script_constant_map()
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
	genome.set("max_cells_per_organism", int(constants.get("UNLIMITED_CELLS", -1)))
	genome.call("set_modes", script.call("solo_photo_modes"))
	return genome

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("NEW_DISH: FAIL %s" % message)

func _finish(scene: Node) -> void:
	print("NEW_DISH: checks=%d failures=%d" % [_checks, _failures])
	scene.queue_free()
	quit(0 if _failures == 0 else 1)
