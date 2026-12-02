extends SceneTree
## v0.79.0 闸门：原生 NaN 追踪必须真的能捕获「写入非有限位置」。
## 手工把一个细胞的位置写成 NaN，跑一 tick，`get_nan_trace()` 必须报 stage 1 并带上原始值。
## 运行：Godot console.exe --headless --path . --script res://tools/NanTraceProbe.gd

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("NAN_TRACE: FAIL ", message)

func _initialize() -> void:
	await process_frame
	if not ClassDB.class_exists("CellSpatial"):
		print("NAN_TRACE: SKIP native unavailable")
		quit(0)
		return
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 200.0
	environment._ready()
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 200.0
	manager.cell_radius = 8.0
	manager._ready()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	manager.call("register_zygote", 1, 0, -1, genome, Vector2(20.0, 0.0), 0.8, 0)
	manager.call("register_zygote", 2, 1, -1, genome, Vector2(40.0, 0.0), 0.8, 0)
	var native_spatial: RefCounted = manager.call("_get_native_spatial") as RefCounted
	if native_spatial == null:
		print("NAN_TRACE: SKIP native instance unavailable")
		quit(0)
		return
	native_spatial.call("reset_nan_trace")
	var clean: Dictionary = native_spatial.call("get_nan_trace") as Dictionary
	_check(not bool(clean.get("valid", true)), "fresh trace must be invalid")

	# 把一个细胞的位置写成 NaN，再跑一 tick —— 积分阶段必须捕获。
	var cells: RefCounted = manager.get("cells") as RefCounted
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
	pos_x[0] = NAN
	cells.set("cell_pos_x", pos_x)
	manager.call("advance_physics_tick", 1.0 / 60.0)
	var trace: Dictionary = native_spatial.call("get_nan_trace") as Dictionary
	print("NAN_TRACE: valid=%s stage=%d cell=%d x=%s vx=%s" % [
		str(trace.get("valid", false)), int(trace.get("stage", 0)), int(trace.get("cell", -1)),
		str(trace.get("x", 0.0)), str(trace.get("vx", 0.0))])
	_check(bool(trace.get("valid", false)), "trace must capture the NaN written into position")
	_check(int(trace.get("stage", 0)) == 1, "stage must be 1 (integration) for a NaN position input")
	_check(int(trace.get("cell", -1)) == 0, "trace must point at the cell whose position was NaN")
	# 复位必须把它救回来。
	var after_x: float = float((cells.get("cell_pos_x") as PackedFloat64Array)[0])
	print("NAN_TRACE: after_reset_x=%s" % str(after_x))
	_check(is_finite(after_x), "project_to_dish must restore a finite position")

	# 复位追踪也要能清空。
	native_spatial.call("reset_nan_trace")
	var cleared: Dictionary = native_spatial.call("get_nan_trace") as Dictionary
	_check(not bool(cleared.get("valid", true)), "reset_nan_trace must clear the trace")

	manager.free()
	environment.free()
	print("NanTraceProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
