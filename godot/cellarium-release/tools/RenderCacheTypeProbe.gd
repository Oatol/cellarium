extends SceneTree
## v0.81.0 闸门：渲染缓存必须接受**当前的**细胞数组。
##
## 背景：位置/速度在 v0.80.0 升为 PackedFloat64Array，但原生 `CellRenderCache.rebuild()`
## 的 `pos_x/pos_y` 还是 PackedFloat32Array —— 调用直接失败、返回空字典，
## 结果是**细胞全部不画，但连线还在**（LinkLayer 是纯 GDScript 路径）。
## headless 不跑渲染，所以这个错只有开窗口才看得见。本闸门直接把真数组喂给 rebuild。
##
## 运行：Godot console.exe --headless --path . --script res://tools/RenderCacheTypeProbe.gd

const CELL_COUNT: int = 24

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("RENDER_CACHE: FAIL ", message)

func _initialize() -> void:
	await process_frame
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 240.0
	environment._ready()
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 240.0
	manager.cell_radius = 7.0
	manager._ready()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	for i in range(CELL_COUNT):
		var angle: float = TAU * float(i) / float(CELL_COUNT)
		var distance: float = 30.0 + 8.0 * float(i % 5)
		manager.call("register_zygote", i + 1, i, -1, genome,
			Vector2(cos(angle), sin(angle)) * distance, 1.0, 0)
	for _tick in range(5):
		manager.call("advance_physics_tick", 1.0 / 60.0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var alive_count: int = int(cells.call("alive_count"))

	_check(ClassDB.class_exists("CellRenderCache"), "CellRenderCache must be registered by the native library")
	if not ClassDB.class_exists("CellRenderCache"):
		print("RENDER_CACHE: checks=%d failures=%d" % [_checks, _failures])
		return
	var cache: RefCounted = ClassDB.instantiate("CellRenderCache") as RefCounted
	_check(cache != null, "CellRenderCache must instantiate")

	var cell_size: float = 64.0
	var result: Dictionary = cache.call("rebuild",
		cells.get("cell_alive"), cells.get("cell_pos_x"), cells.get("cell_pos_y"),
		cells.get("cell_radius_scale"), cells.get("cell_type"), cells.get("cell_org_id"),
		cells.get("cell_color_r"), cells.get("cell_color_g"), cells.get("cell_color_b"),
		cells.get("cell_energy"), cells.get("link_cell_a"), cells.get("link_cell_b"),
		7.0, 0.0, 0.0, 240.0, cell_size, 24, 4096, false) as Dictionary

	_check(not result.is_empty(), "rebuild must return a dictionary (empty = the call failed, cells will not draw)")
	if result.is_empty():
		print("RENDER_CACHE: checks=%d failures=%d" % [_checks, _failures])
		return
	_check(result.has("cell_params"), "rebuild must produce the shader parameter texture")
	var count: int = int(result.get("count", -1))
	_check(count == alive_count, "rebuild count %d must equal alive_count %d" % [count, alive_count])
	var centers: PackedVector2Array = result.get("centers", PackedVector2Array()) as PackedVector2Array
	_check(centers.size() == count, "centers size %d must equal count %d" % [centers.size(), count])
	var bad_centers: int = 0
	for i in range(centers.size()):
		if not (is_finite(centers[i].x) and is_finite(centers[i].y)):
			bad_centers += 1
	_check(bad_centers == 0, "%d rendered centres are not finite" % bad_centers)
	var radii: PackedFloat32Array = result.get("radii", PackedFloat32Array()) as PackedFloat32Array
	var bad_radii: int = 0
	for i in range(radii.size()):
		if not is_finite(radii[i]) or radii[i] <= 0.0:
			bad_radii += 1
	_check(bad_radii == 0, "%d rendered radii are not finite/positive" % bad_radii)

	manager.free()
	environment.free()
	print("RENDER_CACHE: checks=%d failures=%d" % [_checks, _failures])
