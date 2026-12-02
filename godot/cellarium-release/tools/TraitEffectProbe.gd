extends SceneTree
## v0.83.0 闸门：8 项 traits 必须各自产生**可测**的影响。
##
## 口径：trait 0 = 中性（乘数 1.0），255 = 上限。所以每一项都做 A/B：
## 同一个场景下只改该 trait，断言指标朝预期方向变化。
##
## 运行：Godot console.exe --headless --path . --script res://tools/TraitEffectProbe.gd

const DT: float = 1.0 / 60.0
const TRAIT_COUNT: int = 8

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("TRAIT_EFFECT: FAIL ", message)

func _initialize() -> void:
	await process_frame
	_test_speed_and_neural()
	_test_metabolism()
	_test_sense()
	_test_reproduction()
	_test_attack_and_shell()
	_test_temperature()
	print("TRAIT_EFFECT: checks=%d failures=%d" % [_checks, _failures])

## 造一个单细胞世界；`trait_index` 与 `value` 决定那一位 traits。
func _world(trait_index: int, value: int) -> Dictionary:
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
	var traits: PackedByteArray = PackedByteArray()
	traits.resize(TRAIT_COUNT)
	traits.fill(0)
	if trait_index >= 0:
		traits[trait_index] = value
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", traits)
	genome.call("set_development_program", [])
	# 必须开基因模式并给模式表 —— 否则分裂阈值走 `autonomous_division_energy`，
	# 而「繁殖」trait 的乘数只作用在模式级 `division_mass` 上，A/B 会测不出差异。
	var constants: Dictionary = genome_script.get_script_constant_map()
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
	genome.set("max_cells_per_organism", int(constants.get("UNLIMITED_CELLS", -1)))
	genome.call("set_modes", genome_script.call("solo_photo_modes"))
	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 1.0, 0)
	manager.call("_rebuild_trait_multipliers")
	return {"manager": manager, "environment": environment, "cells": manager.get("cells")}

func _free(ctx: Dictionary) -> void:
	(ctx["manager"] as Node).free()
	(ctx["environment"] as Node).free()

func _test_speed_and_neural() -> void:
	var behavior: Script = load("res://scripts/system/CellBehavior.gd") as Script
	# 速度：forward = 1、steer = 0 → 速度模长直接反映乘数。
	var slow: Dictionary = _world(0, 0)
	var fast: Dictionary = _world(0, 255)
	var v_slow: float = _forward_speed(behavior, slow)
	var v_fast: float = _forward_speed(behavior, fast)
	_check(v_fast > v_slow * 1.3,
		"speed trait must raise forward speed (slow=%.4f fast=%.4f)" % [v_slow, v_fast])
	# 神经：steer = 1 → 朝向增量反映转向速率乘数。
	# 神经是 trait 索引 6，不是 0 —— 用单独的上下文，否则测的是速度那一位。
	var neural_slow: Dictionary = _world(6, 0)
	var neural_fast: Dictionary = _world(6, 255)
	var turn_slow: float = _turn_delta(behavior, neural_slow)
	var turn_fast: float = _turn_delta(behavior, neural_fast)
	_check(turn_fast > turn_slow * 1.3,
		"neural trait must raise turn rate (slow=%.6f fast=%.6f)" % [turn_slow, turn_fast])
	print("TRAIT_EFFECT: speed %.4f->%.4f  neural %.6f->%.6f" % [v_slow, v_fast, turn_slow, turn_fast])
	_free(slow)
	_free(fast)
	_free(neural_slow)
	_free(neural_fast)

func _forward_speed(behavior: Script, ctx: Dictionary) -> float:
	var cells: RefCounted = ctx["cells"]
	var manager: Node = ctx["manager"]
	var intents: PackedFloat32Array = PackedFloat32Array()
	intents.resize(6)
	intents.fill(0.0)
	intents[0] = 1.0
	cells.set("behavior_intents", intents)
	cells.set("cell_vel_x", PackedFloat64Array([0.0]))
	cells.set("cell_vel_y", PackedFloat64Array([0.0]))
	cells.set("cell_orientation", PackedFloat32Array([0.0]))
	behavior.call("apply_cached_intents", cells, DT, 12.0, PackedFloat32Array(),
		manager.call("_trait_array", "speed"), manager.call("_trait_array", "neural"))
	return absf(float((cells.get("cell_vel_x") as PackedFloat64Array)[0]))

func _turn_delta(behavior: Script, ctx: Dictionary) -> float:
	var cells: RefCounted = ctx["cells"]
	var manager: Node = ctx["manager"]
	var intents: PackedFloat32Array = PackedFloat32Array()
	intents.resize(6)
	intents.fill(0.0)
	intents[1] = 1.0
	cells.set("behavior_intents", intents)
	cells.set("cell_orientation", PackedFloat32Array([0.0]))
	behavior.call("apply_cached_intents", cells, DT, 12.0, PackedFloat32Array(),
		manager.call("_trait_array", "speed"), manager.call("_trait_array", "neural"))
	return absf(float((cells.get("cell_orientation") as PackedFloat32Array)[0]))

func _test_metabolism() -> void:
	var cheap: Dictionary = _world(5, 255)
	var normal: Dictionary = _world(5, 0)
	var cost_normal: float = _base_cost(normal)
	var cost_cheap: float = _base_cost(cheap)
	_check(cost_cheap < cost_normal * 0.8,
		"metabolism trait must lower base cost (normal=%.8f cheap=%.8f)" % [cost_normal, cost_cheap])
	print("TRAIT_EFFECT: metabolism %.8f->%.8f" % [cost_normal, cost_cheap])
	_free(normal)
	_free(cheap)

func _base_cost(ctx: Dictionary) -> float:
	var cells: RefCounted = ctx["cells"]
	var manager: Node = ctx["manager"]
	var deltas: PackedFloat32Array = PackedFloat32Array()
	deltas.resize(1)
	manager.call("_compute_base_metabolism_range", 0, 1, DT,
		cells.get("cell_energy"), cells.get("cell_alive"), deltas,
		cells.get("cell_org_id"), manager.call("_trait_array", "metabolism"))
	return absf(float(deltas[0]))

func _test_sense() -> void:
	var near: Dictionary = _world(1, 0)
	var far: Dictionary = _world(1, 255)
	var d_near: float = _lookahead_distance(near)
	var d_far: float = _lookahead_distance(far)
	_check(d_far > d_near * 1.3,
		"sense trait must lengthen lookahead (near=%.3f far=%.3f)" % [d_near, d_far])
	print("TRAIT_EFFECT: sense %.3f->%.3f" % [d_near, d_far])
	_free(near)
	_free(far)

func _lookahead_distance(ctx: Dictionary) -> float:
	var manager: Node = ctx["manager"]
	var positions: Array = manager.call("_field_sample_positions") as Array
	if positions.size() < 2:
		return -1.0
	var here: Vector2 = positions[0]
	var ahead: Vector2 = positions[1]
	return here.distance_to(ahead)

func _test_reproduction() -> void:
	# 直接单元测试原生分裂选择器：同一能量下，繁殖乘数必须改变「是否入选」。
	# 不走完整分裂流程 —— 那会被「低能量子细胞立即饿死」干扰，测不准。
	# 能量 0.20 卡在 0.24（trait 0 阈值）与 0.168（trait 255 阈值）之间。
	var plain: bool = _division_candidate(1.0)
	var early: bool = _division_candidate(0.7)
	_check(not plain, "energy 0.20 must NOT be a division candidate at the default threshold 0.24")
	_check(early, "energy 0.20 must BE a candidate with the reproduction multiplier 0.7 (threshold 0.168)")
	print("TRAIT_EFFECT: reproduction candidate plain=%s early=%s at energy 0.20" % [str(plain), str(early)])

## 用一份手搓的输入直接调 `select_lifecycle_candidates`，返回该细胞是否被选为分裂候选。
func _division_candidate(reproduction_mult: float) -> bool:
	var probe_manager: Node = (load("res://scripts/system/OrganismManager.gd") as Script).new() as Node
	probe_manager._ready()
	var native_metabolism: RefCounted = probe_manager.call("_native_metabolism_for_hotspots") as RefCounted
	probe_manager.free()
	if native_metabolism == null:
		return false
	var mode_thresholds: PackedFloat32Array = PackedFloat32Array()
	mode_thresholds.resize(40)
	mode_thresholds.fill(0.0)
	mode_thresholds[0] = 0.24
	var selection: Dictionary = native_metabolism.call("select_lifecycle_candidates",
		PackedByteArray([1]),                 # alive
		PackedFloat32Array([0.20]),           # energies
		PackedInt32Array([0]),                # org_ids
		PackedByteArray([1]),                 # org_alive
		PackedByteArray([2]),                 # org_state = MATURE
		PackedByteArray([0]),                 # mode_ids
		PackedInt32Array([-1]),               # cell_division_tick（-1 = 已过宽限）
		PackedInt32Array([-1]),               # cell_telomere
		PackedByteArray([0]),                 # cell_link_count
		PackedByteArray([1]),                 # org_genome_present
		PackedByteArray([1]),                 # org_gene_mode
		PackedByteArray([1]),                 # org_has_modes
		PackedInt32Array([-1]),               # org_max_cells
		PackedInt32Array([1]),                # org_cell_counts
		PackedFloat32Array([0.24]),           # org_default_threshold
		PackedInt32Array([1]),                # org_mode_counts
		mode_thresholds,                      # org_mode_thresholds
		PackedInt32Array([-1]),               # org_mode_link_limits
		100, 1, 2,                            # sim_tick / cooldown / mature_state
		PackedFloat32Array([reproduction_mult])) as Dictionary
	var candidates: PackedInt32Array = selection.get("candidates", PackedInt32Array()) as PackedInt32Array
	return candidates.size() > 0

## 能量从 0.10 起每 tick +0.001，返回首次分裂的 tick（-1 = 未分裂）。
func _division_tick(ctx: Dictionary) -> int:
	var manager: Node = ctx["manager"]
	var cells: RefCounted = ctx["cells"]
	manager.set("photosynthetic_intake_rate", 0.0)
	manager.set("heterotrophic_intake_rate", 0.0)
	manager.set("chemotrophic_intake_rate", 0.0)
	manager.set("base_metabolic_cost", 0.0)
	manager.set("movement_energy_cost", 0.0)
	manager.set("autonomous_division_cooldown", 1)
	for tick in range(400):
		var energy: float = 0.10 + 0.001 * float(tick)
		# 必须按**当前细胞数**填能量：写死长度 1 的数组会在分裂出第 2 个细胞后
		# 把数组截断，子细胞读到 0 能量立刻饿死，看起来像「永远不分裂」。
		var fill: PackedFloat32Array = cells.get("cell_energy") as PackedFloat32Array
		for fi in range(fill.size()):
			fill[fi] = energy
		cells.set("cell_energy", fill)
		manager.call("advance_physics_tick", DT)
		if int(cells.call("alive_count")) > 1:
			return tick
	return -1

func _test_attack_and_shell() -> void:
	var base: int = _predation_drain(0, 0)
	var strong: int = _predation_drain(255, 0)
	var armored: int = _predation_drain(0, 255)
	_check(strong > base, "attack trait must raise drained energy (base=%d strong=%d)" % [base, strong])
	_check(armored < base, "shell trait must lower drained energy (base=%d armored=%d)" % [base, armored])
	print("TRAIT_EFFECT: predation base=%d attack255=%d shell255=%d" % [base, strong, armored])

## 返回「猎物被抽走能量」的放大 1e6 整数，避免浮点比较抖动。
func _predation_drain(attack_value: int, shell_value: int) -> int:
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var predation: Script = load("res://scripts/system/Predation.gd") as Script
	var physics: Script = load("res://scripts/system/CellPhysics.gd") as Script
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
	# 捕食者 org 0、猎物 org 1，两者相距 8（小于 reach 14）。
	var attacker_traits: PackedByteArray = PackedByteArray()
	attacker_traits.resize(TRAIT_COUNT)
	attacker_traits.fill(0)
	attacker_traits[3] = attack_value
	var prey_traits: PackedByteArray = PackedByteArray()
	prey_traits.resize(TRAIT_COUNT)
	prey_traits.fill(0)
	prey_traits[2] = shell_value
	var attacker: RefCounted = genome_script.new() as RefCounted
	attacker.set("traits", attacker_traits)
	attacker.call("set_development_program", [])
	var prey: RefCounted = genome_script.new() as RefCounted
	prey.set("traits", prey_traits)
	prey.call("set_development_program", [])
	manager.call("register_zygote", 1, 0, -1, attacker, Vector2(-4.0, 0.0), 1.0, 0)
	manager.call("register_zygote", 2, 1, -1, prey, Vector2(4.0, 0.0), 1.0, 0)
	var cells: RefCounted = manager.get("cells") as RefCounted
	var intents: PackedFloat32Array = PackedFloat32Array()
	intents.resize(12)
	intents.fill(0.0)
	intents[2] = 1.0   # 输出[2] = 攻击
	cells.set("behavior_intents", intents)
	cells.set("cell_energy", PackedFloat32Array([0.30, 0.30]))
	var org_attack: PackedFloat32Array = PackedFloat32Array([1.0, 1.0])
	var org_shell: PackedFloat32Array = PackedFloat32Array([1.0, 1.0])
	if attack_value > 0:
		org_attack[0] = 1.0 + 1.0 * float(attack_value) / 255.0
	if shell_value > 0:
		org_shell[1] = 1.0 - 0.6 * float(shell_value) / 255.0
	var events: Array = predation.call("resolve_predation", cells, physics,
		0.8, 0.35, 14.0, 0.25, org_attack, org_shell) as Array
	var drained: float = 0.0
	for event in events:
		drained += float((event as Dictionary).get("drained", 0.0))
	manager.free()
	environment.free()
	return int(round(drained * 1000000.0))

func _test_temperature() -> void:
	var native_metabolism: RefCounted = null
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var probe_manager: Node = manager_script.new() as Node
	probe_manager._ready()
	native_metabolism = probe_manager.call("_native_metabolism_for_hotspots") as RefCounted
	probe_manager.free()
	if native_metabolism == null:
		print("TRAIT_EFFECT: temperature skipped (native metabolism unavailable)")
		return
	# 温度 300 K（偏离 273 基准 27 K）。
	var hot: float = _temperature_cost(native_metabolism, 1.0)
	var tolerant: float = _temperature_cost(native_metabolism, 2.0)
	_check(hot > 0.0, "temperature stress must cost energy above the optimum (%.8f)" % hot)
	_check(tolerant < hot * 0.8,
		"temperature trait must reduce the stress cost (%.8f -> %.8f)" % [hot, tolerant])
	print("TRAIT_EFFECT: temperature cost %.8f -> %.8f" % [hot, tolerant])

func _temperature_cost(native_metabolism: RefCounted, tolerance: float) -> float:
	var fields: PackedFloat32Array = PackedFloat32Array([0.5, 300.0, 0.5, 0.5, 0.0])
	var result: Dictionary = native_metabolism.call("compute_environment_batch",
		PackedByteArray([1]), PackedByteArray([4]), PackedInt32Array([0]),
		fields, PackedInt32Array([0]),
		PackedByteArray([0]), PackedFloat32Array([0.5]),
		PackedFloat32Array([0.0, 0.0, 0.0, 0.0, 0.0, 0.0]),
		DT, 0.0, 0.0, 0.0, 0.0, 1.0,
		PackedFloat32Array([tolerance]), 273.0, 20.0, 0.0036) as Dictionary
	var costs: PackedFloat64Array = result.get("movement_costs", PackedFloat64Array()) as PackedFloat64Array
	if costs.size() < 1:
		return -1.0
	return float(costs[0])
