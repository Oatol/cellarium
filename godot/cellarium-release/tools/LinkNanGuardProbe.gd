extends SceneTree
## v0.81.0 闸门：一个异常坐标**不得**通过连接把 NaN 灌给邻居。
##
## 背景：连接求解器里 `nx = dx * inverse`。`distance` 一旦溢出成 inf，
## `inverse = 1/inf = 0`、`nx = dx * 0`，而 `correction = inf`，
## 于是 `pos + nx*correction = 0 * inf = NaN`。原来只检查 a 侧、b 侧完全没保护，
## 实测一 tick 有 18 个细胞同时被复位 —— 就是这条传播链。
##
## 运行：Godot console.exe --headless --path . --script res://tools/LinkNanGuardProbe.gd

## 1e200 在 double 里是有限值，但平方后溢出成 inf —— 正好触发 `0 * inf`。
const HUGE_VALUE: float = 1e200

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("LINK_NAN: FAIL ", message)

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
	# 同一个体内造 A(左) — B(中) — C(右) 三点一线。`link_cells` 要求同 org，
	# 所以不能各注册一个 zygote（那是三个独立个体，连接会被拒）。
	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 1.0, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var right: int = int(cells.call("divide_cell", 0, 0.0, 10.5))
	var left: int = int(cells.call("divide_cell", 0, PI, 10.5))
	_check(right > 0 and left > 0, "probe must be able to split into three cells")
	if right <= 0 or left <= 0:
		print("LINK_NAN: checks=%d failures=%d" % [_checks, _failures])
		return
	cells.call("link_cells", 0, right, 0.0)
	cells.call("link_cells", 0, left, 0.0)
	for _tick in range(3):
		manager.call("advance_physics_tick", 1.0 / 60.0)

	# 把中间那个细胞（index 0）打成「有限但平方溢出」的坐标
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
	pos_x[0] = HUGE_VALUE
	cells.set("cell_pos_x", pos_x)
	var link_count: int = int((cells.get("link_cell_a") as PackedInt32Array).size())
	_check(link_count >= 2, "probe needs at least 2 links (got %d)" % link_count)

	manager.call("advance_physics_tick", 1.0 / 60.0)

	pos_x = cells.get("cell_pos_x") as PackedFloat64Array
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
	var alive: PackedByteArray = cells.get("cell_alive") as PackedByteArray
	var non_finite: int = 0
	for i in range(pos_x.size()):
		if alive[i] == 0:
			continue
		if not (is_finite(pos_x[i]) and is_finite(pos_y[i])):
			non_finite += 1
			print("LINK_NAN: cell #%d is still non-finite (%.3f, %.3f)" % [i, pos_x[i], pos_y[i]])
	_check(non_finite == 0, "%d cells ended the tick with a non-finite position" % non_finite)
	# 邻居必须完全没被污染：A 和 C 应保持在静息距附近
	_check(absf(pos_x[left]) < 100.0, "neighbour A must not be dragged away (x=%.3f)" % pos_x[left])
	_check(absf(pos_x[right]) < 100.0, "neighbour C must not be dragged away (x=%.3f)" % pos_x[right])

	# 确认走的是「连接约束发现非有限值并跳过」这条路（stage 3），
	# 而不是碰巧因为别的原因没跑约束 —— 否则这个闸门是空转的。
	var spatial: RefCounted = manager.call("_get_native_spatial") as RefCounted
	if spatial != null and spatial.has_method("get_nan_trace"):
		var trace: Dictionary = spatial.call("get_nan_trace") as Dictionary
		_check(bool(trace.get("valid", false)), "the link guard must record a trace entry")
		_check(int(trace.get("stage", 0)) == 3,
			"trace stage must be 3 (link constraint skipped), got %d" % int(trace.get("stage", 0)))

	manager.free()
	environment.free()
	print("LINK_NAN: checks=%d failures=%d" % [_checks, _failures])
