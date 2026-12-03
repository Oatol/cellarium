extends SceneTree
## v0.90.0 闸门：食物必须是**有限实体**（Cell Lab 的 Food[] 方法）。
##
## 口径：营养场只散发气味供趋化，不再供能；异养细胞（受精卵 / 吞噬）从颗粒取能，
## 颗粒质量即能量，吃完消失。若这条不成立，「食物有限」就是假的，种群必然指数增长。
##
## 运行：Godot console.exe --headless --path . --script res://tools/FoodIntakeProbe.gd

const DT: float = 1.0 / 60.0
const TYPE_ZYGOTE: int = 0
const TYPE_PHAGOCYTE: int = 6
const TYPE_PHOTOCYTE: int = 4

var _checks: int = 0
var _failures: int = 0

func _check(condition: bool, message: String) -> void:
	_checks += 1
	if not condition:
		_failures += 1
		print("FOOD_INTAKE: FAIL ", message)

func _initialize() -> void:
	await process_frame
	_test_particle_is_energy()
	_test_field_is_not_energy()
	_test_particle_exhausts()
	_test_no_food_starves()
	print("FOOD_INTAKE: checks=%d failures=%d" % [_checks, _failures])

func _world(type_id: int) -> Dictionary:
	var genome_script: Script = load("res://scripts/core/data/Genome.gd") as Script
	var manager_script: Script = load("res://scripts/system/OrganismManager.gd") as Script
	var environment_script: Script = load("res://scripts/system/EnvironmentManager.gd") as Script
	var environment: Node = environment_script.new() as Node
	environment.dish_center = Vector2.ZERO
	environment.dish_radius = 240.0
	environment.light_source_mode = 0
	environment.light_intensity = 0.0
	environment._ready()
	environment.call("apply_light_settings")
	var manager: Node = manager_script.new() as Node
	manager.environment_manager = environment
	manager.dish_center = Vector2.ZERO
	manager.dish_radius = 240.0
	manager.cell_radius = 7.0
	manager._ready()
	var constants: Dictionary = genome_script.get_script_constant_map()
	var genome: RefCounted = genome_script.new() as RefCounted
	genome.set("traits", PackedByteArray([0, 0, 0, 0, 0, 0, 0, 0]))
	genome.call("set_development_program", [])
	genome.set("flags", int(constants.get("FLAG_GENE_MODE", 2)))
	genome.set("max_cells_per_organism", int(constants.get("UNLIMITED_CELLS", -1)))
	genome.call("set_modes", genome_script.call("solo_photo_modes"))
	manager.call("register_zygote", 1, 0, -1, genome, Vector2.ZERO, 0.1, type_id)
	var cells: RefCounted = manager.get("cells") as RefCounted
	cells.set("cell_type", PackedByteArray([type_id]))
	return {"manager": manager, "environment": environment, "cells": cells,
		"store": environment.get("food_store") as RefCounted}

func _free(ctx: Dictionary) -> void:
	(ctx["manager"] as Node).free()
	(ctx["environment"] as Node).free()

## 颗粒质量下降 == 细胞能量上升（没有凭空产生、也没有蒸发）。
func _test_particle_is_energy() -> void:
	var ctx: Dictionary = _world(TYPE_PHAGOCYTE)
	var cells: RefCounted = ctx["cells"]
	var store: RefCounted = ctx["store"]
	# 关掉基础代谢与移动成本，否则「净增」里混进了本 tick 的代谢支出，
	# 无法逐位核对「吃到的 == 颗粒少的」。
	(ctx["manager"] as Node).set("base_metabolic_cost", 0.0)
	(ctx["manager"] as Node).set("movement_energy_cost", 0.0)
	store.call("spawn", Vector2.ZERO, 0.05)
	var before_energy: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
	var before_mass: float = float(store.call("get_mass", 0))
	(ctx["manager"] as Node).call("advance_physics_tick", DT)
	var after_energy: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
	var after_mass: float = float(store.call("get_mass", 0))
	var gained: float = after_energy - before_energy
	var lost: float = before_mass - after_mass
	print("FOOD_INTAKE: particle gained=%.8f lost=%.8f" % [gained, lost])
	_check(gained > 0.0, "phagocyte must gain energy from a food particle")
	_check(absf(gained - lost) < 1e-7,
		"energy gained must equal food mass lost (gained=%.8f lost=%.8f)" % [gained, lost])
	_free(ctx)

## 营养场本身不再供能：把场灌满、不放颗粒，细胞不应该涨。
func _test_field_is_not_energy() -> void:
	var ctx: Dictionary = _world(TYPE_ZYGOTE)
	var cells: RefCounted = ctx["cells"]
	var environment: Node = ctx["environment"]
	# 直接往营养场灌大量值（模拟旧版每 tick 注入）。
	for i in range(120):
		environment.call("apply_nutrient_sources", 0)
		environment.call("advance_field_tick")
	var before: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
	for i in range(30):
		(ctx["manager"] as Node).call("advance_physics_tick", DT)
	var after: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
	print("FOOD_INTAKE: field_only delta=%.8f" % (after - before))
	_check(after <= before + 1e-9,
		"nutrient field must not feed heterotrophs (delta=%.9f)" % (after - before))
	_free(ctx)

## 颗粒吃完后不再供能。
func _test_particle_exhausts() -> void:
	var ctx: Dictionary = _world(TYPE_PHAGOCYTE)
	var cells: RefCounted = ctx["cells"]
	var store: RefCounted = ctx["store"]
	store.call("spawn", Vector2.ZERO, 0.01)
	var gained_first: float = 0.0
	var before: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
	(ctx["manager"] as Node).call("advance_physics_tick", DT)
	gained_first = float((cells.get("cell_energy") as PackedFloat32Array)[0]) - before
	var mass_after: float = float(store.call("get_mass", 0)) if int(store.call("active_count")) > 0 else 0.0
	# 继续跑，颗粒已被吃空 / 被回收
	for i in range(40):
		store.call("advance", DT)
		(ctx["manager"] as Node).call("advance_physics_tick", DT)
	var second_before: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
	(ctx["manager"] as Node).call("advance_physics_tick", DT)
	var gained_second: float = float((cells.get("cell_energy") as PackedFloat32Array)[0]) - second_before
	print("FOOD_INTAKE: exhaust first=%.8f mass_after=%.8f second=%.8f" % [
		gained_first, mass_after, gained_second])
	_check(gained_first > 0.0, "first tick on a particle must gain")
	_check(gained_second <= 1e-9,
		"after the particle is gone the cell must gain nothing (got %.9f)" % gained_second)
	_free(ctx)

## 没有食物时异养细胞净能量为负（会饿死），这是「食物有限」的直接后果。
func _test_no_food_starves() -> void:
	var ctx: Dictionary = _world(TYPE_ZYGOTE)
	var cells: RefCounted = ctx["cells"]
	var before: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
	for i in range(120):
		(ctx["manager"] as Node).call("advance_physics_tick", DT)
	var after: float = float((cells.get("cell_energy") as PackedFloat32Array)[0])
	print("FOOD_INTAKE: no_food delta=%.8f" % (after - before))
	_check(after < before, "without food a heterotroph must lose energy (delta=%.8f)" % (after - before))
	_free(ctx)
