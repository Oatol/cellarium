extends SceneTree
## v0.80.0 闸门：接触力必须**有界**且在相切距平滑归零。
##
## 背景：Cell Lab 的 `dA = 500·d50/k_eff/s` 里那个 `/s` 在 s→0 时按 1/s 发散。
## Cell Lab 是 Java double，发散了也不会变 inf/NaN；我们是 float32 链，深重叠
## （分裂出生距 0.2r）时会把速度推到几十个半径/tick，位置随即溢出。
## 本闸门直接扫距离，验证：有限、相切归零、有上界、等半径时单调。
##
## 运行：Godot console.exe --headless --path . --script res://tools/ContactForceBoundProbe.gd

const CELL_RADIUS: float = 8.0
## 扫描倍率（相对 r1+r2）。0.02 起 = 深重叠，1.0 = 相切，>1 = 分离。
const SWEEP: Array[float] = [
	0.02, 0.05, 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9,
	0.95, 0.99, 1.0, 1.01, 1.1, 1.3, 1.6, 2.0,
]
## 上界：d50 最大 4·min²、分母钳到 0.5·sum，再乘 dt=1/60。
## 取 4·cell_radius 作为宽松上限（实测等半径约 0.53，远低于此）。
const MAGNITUDE_LIMIT: float = 4.0 * 8.0

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("CONTACT_FORCE: FAIL ", message)

func _initialize() -> void:
	await process_frame
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var physics_script: Script = load("res://scripts/system/CellPhysics.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 512.0
	environment._ready()
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 512.0
	manager.cell_radius = CELL_RADIUS
	manager._ready()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 1.0, 0)
	manager.call("register_zygote", 2, 1, -1, genome, Vector2.ZERO, 1.0, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var native_spatial: RefCounted = manager.call("_get_native_spatial") as RefCounted

	# 三种半径组合：等半径、小+大、大+小（后者最容易踩 Heron 的负数域）
	var configs: Array = [
		{"name": "equal 1.0/1.0", "s1": 1.0, "s2": 1.0},
		{"name": "small+big 0.5/1.0", "s1": 0.5, "s2": 1.0},
		{"name": "big+small 2.0/0.6", "s1": 2.0, "s2": 0.6},
	]
	for config in configs:
		_sweep(cells, native_spatial, physics_script, config)

	# 等半径的单调性单独断言（不等半径时 d50 在内含临界两侧都归零，本来非单调）
	_check_monotone(cells, native_spatial, physics_script)

	print("CONTACT_FORCE: checks=%d failures=%d" % [_checks, _failures])

func _set_radii(cells: RefCounted, s1: float, s2: float) -> void:
	var scales: PackedFloat32Array = cells.get("cell_radius_scale") as PackedFloat32Array
	scales[0] = s1
	scales[1] = s2
	cells.set("cell_radius_scale", scales)

func _set_distance(cells: RefCounted, distance: float) -> void:
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x") as PackedFloat64Array
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y") as PackedFloat64Array
	pos_x[0] = -distance * 0.5
	pos_y[0] = 0.0
	pos_x[1] = distance * 0.5
	pos_y[1] = 0.0
	cells.set("cell_pos_x", pos_x)
	cells.set("cell_pos_y", pos_y)

func _magnitude(cells: RefCounted, native_spatial: RefCounted, physics_script: Script) -> float:
	var forces: PackedFloat32Array
	if native_spatial != null:
		forces = native_spatial.call("accumulate_contact_forces",
			cells.get("cell_pos_x"), cells.get("cell_pos_y"), cells.get("cell_alive"),
			cells.get("cell_radius_scale"), cells.get("cell_stiffness"),
			CELL_RADIUS, CELL_RADIUS * 4.0,
			cells.get("link_cell_a"), cells.get("link_cell_b"),
			1.0, 1.0 / 60.0, 0.4, 0.15) as PackedFloat32Array
	else:
		forces = physics_script.call("accumulate_contact_forces", cells, CELL_RADIUS,
			1.0, 1.0 / 60.0, 0.4, 0.15, 0.15) as PackedFloat32Array
	if forces.size() < 3:
		return NAN
	# 力的第一分量是 cell 0 的 (fx, fy, spin)；等半径时按质量 1 分配，直接取模长。
	return Vector2(forces[0], forces[1]).length()

func _sweep(cells: RefCounted, native_spatial: RefCounted, physics_script: Script, config: Dictionary) -> void:
	var s1: float = float(config["s1"])
	var s2: float = float(config["s2"])
	var label: String = str(config["name"])
	_set_radii(cells, s1, s2)
	var sum_radius: float = CELL_RADIUS * (s1 + s2)
	var previous: float = INF
	var peak: float = 0.0
	for ratio in SWEEP:
		var distance: float = float(ratio) * sum_radius
		_set_distance(cells, distance)
		var magnitude: float = _magnitude(cells, native_spatial, physics_script)
		_check(is_finite(magnitude), "%s ratio=%.2f magnitude not finite (%s)" % [label, ratio, str(magnitude)])
		if not is_finite(magnitude):
			continue
		_check(magnitude >= -1e-6, "%s ratio=%.2f magnitude negative (%.6f)" % [label, ratio, magnitude])
		_check(magnitude <= MAGNITUDE_LIMIT,
			"%s ratio=%.2f magnitude %.4f exceeds bound %.4f" % [label, ratio, magnitude, MAGNITUDE_LIMIT])
		if ratio >= 1.0:
			_check(magnitude < 1e-4,
				"%s ratio=%.2f must be zero at/after tangency (%.6f)" % [label, ratio, magnitude])
		peak = maxf(peak, magnitude)
		previous = magnitude
	print("CONTACT_FORCE: %s peak=%.4f sum_r=%.2f" % [label, peak, sum_radius])

func _check_monotone(cells: RefCounted, native_spatial: RefCounted, physics_script: Script) -> void:
	_set_radii(cells, 1.0, 1.0)
	var sum_radius: float = CELL_RADIUS * 2.0
	var previous: float = -1.0
	var violations: int = 0
	# 从相切往深重叠扫（距离递减），力应单调不减。
	var ratios: Array[float] = [1.0, 0.95, 0.9, 0.8, 0.7, 0.6, 0.5, 0.4, 0.3, 0.2, 0.1, 0.05, 0.02]
	for ratio in ratios:
		_set_distance(cells, ratio * sum_radius)
		var magnitude: float = _magnitude(cells, native_spatial, physics_script)
		if not is_finite(magnitude):
			continue
		if previous >= 0.0 and magnitude < previous - 1e-6:
			violations += 1
			print("CONTACT_FORCE: monotone break at ratio=%.2f (%.6f < %.6f)" % [ratio, magnitude, previous])
		previous = magnitude
	_check(violations == 0, "equal-radius force must grow monotonically as overlap deepens (%d breaks)" % violations)
