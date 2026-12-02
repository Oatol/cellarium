extends SceneTree
## v0.60 闸门：行为输入的场归一化。
## 修复前，场值直接 clamp(-1,1)：营养 1.0 恒等于 1.0、温度 273 K 恒等于 1.0，
## 8 个输入里 5 个是常数，行为网络等于瞎的。本闸门同时验证「修复有效」与「旧行为确实无区分度」。
## 运行：Godot console.exe --headless --path . --script res://tools/BehaviorInputProbe.gd

const RESOLUTION: int = 32
## v0.66.0：行为网络输入维度（8 → 10），下面按 cell_index * INPUT_COUNT 取通道。
const INPUT_COUNT: int = 10
const DISH_RADIUS: float = 256.0

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("BEHAVIOR_INPUT: FAIL ", message)

func _make_field() -> RefCounted:
	var script: Script = load("res://scripts/system/EnvironmentField.gd") as Script
	var field: RefCounted = script.new() as RefCounted
	# 营养基线 1.0、温度 273 K、氧气 0、光照 0.6、信号 0 —— 与真实默认预设一致。
	var defaults: PackedFloat32Array = PackedFloat32Array([1.0, 273.0, 0.0, 0.6, 0.0])
	field.call("configure", RESOLUTION, Vector2.ZERO, DISH_RADIUS, defaults, false)
	# 在皿心注入一个营养峰，制造可检测的空间差异。
	field.call("add_source", 0, RESOLUTION / 2, RESOLUTION / 2, 2.0)
	field.call("diffuse_tick")
	return field

func _inputs_at(native_spatial: RefCounted, field: RefCounted, positions: Array[Vector2],
		baseline: PackedFloat32Array, scale: PackedFloat32Array) -> PackedFloat32Array:
	var flat: PackedFloat32Array = field.call("sample_cells_flat", positions) as PackedFloat32Array
	var sample_indices: PackedInt32Array = PackedInt32Array()
	sample_indices.resize(positions.size())
	for i in range(positions.size()):
		sample_indices[i] = i
	var energies: PackedFloat32Array = PackedFloat32Array()
	energies.resize(positions.size())
	energies.fill(0.5)
	var alive: PackedByteArray = PackedByteArray()
	alive.resize(positions.size())
	alive.fill(1)
	var types: PackedByteArray = PackedByteArray()
	types.resize(positions.size())
	types.fill(0)
	var pos_x: PackedFloat64Array = PackedFloat64Array()
	var pos_y: PackedFloat64Array = PackedFloat64Array()
	pos_x.resize(positions.size())
	pos_y.resize(positions.size())
	for i in range(positions.size()):
		pos_x[i] = positions[i].x
		pos_y[i] = positions[i].y
	return native_spatial.call("collect_inputs_grid",
		pos_x, pos_y, energies, alive, types, flat, sample_indices, 64.0, 1.0,
		baseline, scale) as PackedFloat32Array

func _initialize() -> void:
	await process_frame
	if not ClassDB.class_exists("CellSpatial"):
		print("BEHAVIOR_INPUT: SKIP native CellSpatial unavailable")
		quit(0)
		return
	var native_spatial: RefCounted = ClassDB.instantiate("CellSpatial") as RefCounted
	if native_spatial == null or not native_spatial.has_method("collect_inputs_grid"):
		print("BEHAVIOR_INPUT: SKIP collect_inputs_grid unavailable")
		quit(0)
		return

	var field: RefCounted = _make_field()
	# 近处（皿心，营养峰）与远处（靠近皿边，基线营养）。
	var near_pos: Vector2 = Vector2(0.0, 0.0)
	var far_pos: Vector2 = Vector2(180.0, 0.0)
	var positions: Array[Vector2] = [near_pos, far_pos]

	# 1) 归一化后的输入：近处营养必须显著高于远处。
	var baseline: PackedFloat32Array = PackedFloat32Array([1.0, 273.0, 0.0, 0.6, 0.0])
	var scale: PackedFloat32Array = PackedFloat32Array([0.05, 10.0, 0.10, 0.30, 0.20])
	var norm_inputs: PackedFloat32Array = _inputs_at(native_spatial, field, positions, baseline, scale)
	var near_nutrient: float = norm_inputs[0]
	var far_nutrient: float = norm_inputs[INPUT_COUNT]
	print("BEHAVIOR_INPUT: near_nutrient=%.4f far_nutrient=%.4f" % [near_nutrient, far_nutrient])
	_check(near_nutrient > far_nutrient + 0.05, "nutrient peak must be distinguishable after normalization")
	_check(near_nutrient > 0.0, "nutrient peak must map to a positive input")
	# 温度：均匀 273 K、baseline 也是 273 → 归一化后恒 0（正确表达「没有温度梯度」）。
	_check(absf(norm_inputs[1]) < 1e-4, "uniform temperature must normalize to 0, not 1.0 (got %.4f)" % norm_inputs[1])
	_check(absf(norm_inputs[INPUT_COUNT + 1]) < 1e-4, "uniform temperature must normalize to 0 at every cell")

	# 2) 旧行为（baseline=0、scale=1）：营养与温度都被钳成常数，二者无区分度。
	var legacy_inputs: PackedFloat32Array = _inputs_at(native_spatial, field, positions,
		PackedFloat32Array(), PackedFloat32Array())
	print("BEHAVIOR_INPUT: legacy near=%.4f far=%.4f temp=%.4f" % [
		legacy_inputs[0], legacy_inputs[INPUT_COUNT], legacy_inputs[1]])
	# 旧行为下近处被钳到 1.0、远处是 0.9996 —— 差 0.0004，等于没有信息。
	# 注意不能断言「完全相等」：clamp 只把超过 1 的钳住，基线以下的值原样保留。
	_check(absf(legacy_inputs[0] - legacy_inputs[INPUT_COUNT]) < 0.01,
		"legacy clamp must leave both nutrient samples within 0.01 of each other (documents the bug)")
	_check(absf(legacy_inputs[1] - 1.0) < 1e-4,
		"legacy clamp must pin 273 K to 1.0 (documents the bug)")

	# 3) 梯度：前方采样点营养高于脚下时，差分为正。
	var ahead_pos: Vector2 = Vector2(0.0, 0.0)
	var here_pos: Vector2 = Vector2(140.0, 0.0)
	var grad_positions: Array[Vector2] = [here_pos, ahead_pos]
	var grad_flat: PackedFloat32Array = field.call("sample_cells_flat", grad_positions) as PackedFloat32Array
	var gradient: float = (float(grad_flat[5]) - float(grad_flat[0])) / scale[0]
	gradient = clampf(gradient, -1.0, 1.0)
	print("BEHAVIOR_INPUT: gradient(here->ahead)=%.4f" % gradient)
	_check(gradient > 0.05, "gradient toward the nutrient peak must be positive")

	print("BehaviorInputProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)
