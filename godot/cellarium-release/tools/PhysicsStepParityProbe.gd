extends SceneTree
## v0.55.0：`CellSpatial.step_verlet_and_links` 与 GDScript `CellPhysics.step` 的逐位闸门。
##
## 连接求解改成 Cell Lab 端点模型后（端点 = 中心 + 臂长·dir(朝向 + 局部角)），
## 原生与回退必须逐位一致，否则 native/CPU 两条路径会静默分叉。这里不再手抄一份算式，
## 而是**直接调用真实的 GDScript 实现**作为参考 —— 抄写版会随实现漂移，闸门就失效了。
##
## 用法：console.exe --headless --path <proj> --script res://tools/PhysicsStepParityProbe.gd

const N: int = 500
const LINK_COUNT: int = 450
const CELL_RADIUS: float = 7.0
const DT: float = 1.0 / 60.0

var failures: int = 0
var checked: int = 0

func _initialize() -> void:
	if not ClassDB.class_exists("CellSpatial"):
		print("PHYSICS_STEP_PARITY: SKIP (CellSpatial not registered)")
		quit(0)
		return
	var cell_script: Script = load("res://scripts/core/data/CellArray.gd") as Script
	var physics_script: Script = load("res://scripts/system/CellPhysics.gd") as Script
	var constants: Dictionary = physics_script.get_script_constant_map()
	var damping: float = float(constants.get("DAMPING", 0.98))
	var iterations: int = int(constants.get("CONSTRAINT_ITERATIONS", 2))

	var rng: RandomNumberGenerator = RandomNumberGenerator.new()
	rng.seed = 20261129
	var cells: RefCounted = cell_script.new()
	cells.set("max_cell_capacity", N + 1)
	for i in range(N):
		cells.call("append_cell", 0, Vector2.ZERO, 0.2, 0)

	var pos_x: PackedFloat64Array = PackedFloat64Array()
	var pos_y: PackedFloat64Array = PackedFloat64Array()
	var prev_x: PackedFloat64Array = PackedFloat64Array()
	var prev_y: PackedFloat64Array = PackedFloat64Array()
	var alive: PackedByteArray = PackedByteArray()
	var scales: PackedFloat32Array = PackedFloat32Array()
	var orientations: PackedFloat32Array = PackedFloat32Array()
	var counts: PackedByteArray = PackedByteArray()
	pos_x.resize(N); pos_y.resize(N); prev_x.resize(N); prev_y.resize(N)
	alive.resize(N); scales.resize(N); orientations.resize(N); counts.resize(N)
	for i in range(N):
		pos_x[i] = rng.randf_range(-120.0, 120.0)
		pos_y[i] = rng.randf_range(-120.0, 120.0)
		prev_x[i] = pos_x[i] - rng.randf_range(-2.0, 2.0)
		prev_y[i] = pos_y[i] - rng.randf_range(-2.0, 2.0)
		alive[i] = 1 if rng.randi_range(0, 9) != 0 else 0
		scales[i] = rng.randf_range(0.6, 1.4)
		orientations[i] = rng.randf_range(0.0, TAU)

	var link_a: PackedInt32Array = PackedInt32Array()
	var link_b: PackedInt32Array = PackedInt32Array()
	var offsets: PackedFloat32Array = PackedFloat32Array()
	var local_a: PackedFloat32Array = PackedFloat32Array()
	var local_b: PackedFloat32Array = PackedFloat32Array()
	var rest: PackedFloat32Array = PackedFloat32Array()
	for i in range(LINK_COUNT):
		var a: int = rng.randi_range(0, N - 1)
		var b: int = rng.randi_range(0, N - 1)
		if a == b:
			b = (b + 1) % N
		link_a.append(a)
		link_b.append(b)
		offsets.append(rng.randf_range(0.0, 2.0))
		local_a.append(rng.randf_range(-PI, PI))
		local_b.append(rng.randf_range(-PI, PI))
		rest.append(0.0)
		if counts[a] < 200:
			counts[a] = mini(255, int(counts[a]) + 1)
		if counts[b] < 200:
			counts[b] = mini(255, int(counts[b]) + 1)
	# `link_rest_length` 只是派生缓存（求解器不读），但 `remove_link` 会同步删它 —— 必须等长。
	var original_links: int = link_a.size()

	# 同一份数据写进 CellArray（参考实现）与扁平数组（原生）。
	cells.set("cell_pos_x", pos_x)
	cells.set("cell_pos_y", pos_y)
	cells.set("cell_prev_x", prev_x)
	cells.set("cell_prev_y", prev_y)
	cells.set("cell_alive", alive)
	cells.set("cell_radius_scale", scales)
	cells.set("cell_orientation", orientations)
	cells.set("cell_link_count", counts)
	cells.set("link_cell_a", link_a)
	cells.set("link_cell_b", link_b)
	cells.set("link_rest_length", rest)
	cells.set("link_offset", offsets)
	cells.set("link_local_a", local_a)
	cells.set("link_local_b", local_b)

	var cpp: RefCounted = ClassDB.instantiate("CellSpatial") as RefCounted
	var native: Dictionary = cpp.call("step_verlet_and_links",
		pos_x, pos_y, prev_x, prev_y, alive,
		link_a, link_b, offsets, counts,
		orientations, local_a, local_b,
		scales, CELL_RADIUS,
		float(constants.get("LINK_GAP_RATIO", 0.4)),
		damping, iterations,
		float(constants.get("LINK_STIFFNESS", 0.55)),
		float(constants.get("LINK_HARDEN_GAIN", 2.0)),
		float(constants.get("LINK_HARDEN_RATIO", 2.5)),
		float(constants.get("LINK_VELOCITY_DAMPING", 0.12)),
		float(constants.get("LINK_TEAR_RATIO", 2.4)),
		float(constants.get("LINK_ROTATION_GAIN", 0.10)),
		float(constants.get("LINK_ROTATION_MAX_STEP", 0.08))) as Dictionary

	physics_script.call("step", cells, DT, CELL_RADIUS)

	_compare("pos_x", native["pos_x"] as PackedFloat64Array, cells.get("cell_pos_x") as PackedFloat64Array)
	_compare("pos_y", native["pos_y"] as PackedFloat64Array, cells.get("cell_pos_y") as PackedFloat64Array)
	_compare("prev_x", native["prev_x"] as PackedFloat64Array, cells.get("cell_prev_x") as PackedFloat64Array)
	_compare("prev_y", native["prev_y"] as PackedFloat64Array, cells.get("cell_prev_y") as PackedFloat64Array)
	_compare("orientation", native["orientation"] as PackedFloat32Array, cells.get("cell_orientation") as PackedFloat32Array)
	# 内核只报索引、不改连接数组；参考实现会真的删掉断开的连接 —— 比数量即可。
	# 注意：`cells` 里的连接数组与本地 `link_a` 共享底层缓冲，参考实现删连接后本地数组会
	# 一起缩短，所以「删前总数」必须提前存下来。
	var broken: PackedInt32Array = native["break_links"] as PackedInt32Array
	var remaining: int = int((cells.get("link_cell_a") as PackedInt32Array).size())
	checked += 1
	if remaining != original_links - broken.size():
		failures += 1
		print("PHYSICS_STEP_PARITY: FAIL break count native=%d ref=%d (links %d -> %d)" % [
			broken.size(), original_links - remaining, original_links, remaining])
	print("PHYSICS_STEP_PARITY: links=%d broken=%d" % [original_links, broken.size()])
	print("PHYSICS_STEP_PARITY: checked=%d failures=%d" % [checked, failures])
	print("PHYSICS_STEP_PARITY: %s" % ["OK" if failures == 0 else "FAIL"])
	quit(0 if failures == 0 else 1)

## v0.80.0：位置/速度是 PackedFloat64Array，朝向仍是 PackedFloat32Array —— 用 Variant
## 接收两者，按元素逐位比较（两者都支持 `[]` 与 `size()`）。
func _compare(key: String, cpp: Variant, reference: Variant) -> void:
	if cpp.size() != reference.size():
		failures += 1
		print("PHYSICS_STEP_PARITY: FAIL %s size %d/%d" % [key, cpp.size(), reference.size()])
		return
	for i in range(cpp.size()):
		checked += 1
		if cpp[i] != reference[i]:
			failures += 1
			if failures <= 5:
				print("PHYSICS_STEP_PARITY: FAIL %s[%d] cpp=%.9f ref=%.9f" % [key, i, cpp[i], reference[i]])
