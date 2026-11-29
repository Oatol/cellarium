extends SceneTree
## v0.55.0：细胞槽位复用闸门。
##
## 用户报告：「细胞累计数到 8000 左右时，剩下的细胞无论如何都不会分裂了」。
## 根因：`CellArray.append_cell` / `divide_cell` 的闸门是 `size() >= max_cell_capacity`，
## 而 `size()` 是**含死亡槽位的数组长度，只增不减**（`remove_cell` 只把 `cell_alive` 置 0，
## 没有压缩）。累计出生达到 8000 后槽位永久耗尽 → 即使有细胞死亡也再也无法分裂。
## 存活数只是恰好略小于 8000（截图 7997），看起来像「到 8000 就停」。
##
## 判据：
##   1. 容量用满后 `append_cell` 必须失败（不能无限增长）。
##   2. 释放若干槽位后，`append_cell` 必须成功，且 `size()` 不再增长（复用而非追加）。
##   3. 复用的槽位必须是「干净的新细胞」——能量/类型/模式/端粒/分裂 tick/朝向/连接数
##      全部回到 append 缺省值（漏一个就会继承死者状态）。
##   4. `divide_cell` 在「槽位已满但存在空闲槽」时必须能分裂。
##
## 用法：console.exe --headless --path <proj> --script res://tools/CellSlotReuseProbe.gd

const CELL_ARRAY_SCRIPT: Script = preload("res://scripts/core/data/CellArray.gd")
const CAPACITY: int = 4

var _checks: int = 0
var _failures: int = 0

func _initialize() -> void:
	await process_frame
	_check_full_capacity_rejects()
	_check_reuse_is_lifo()
	_check_reused_slot_is_clean()
	_check_division_after_death()
	print("CellSlotReuseProbe: checks=%d failures=%d" % [_checks, _failures])
	quit(1 if _failures > 0 else 0)

func _make_array() -> RefCounted:
	var array: RefCounted = CELL_ARRAY_SCRIPT.new()
	array.set("max_cell_capacity", CAPACITY)
	return array

func _check(label: String, condition: bool, detail: String = "") -> void:
	_checks += 1
	if condition:
		return
	_failures += 1
	print("CellSlotReuseProbe FAIL: %s %s" % [label, detail])

func _check_full_capacity_rejects() -> void:
	var array: RefCounted = _make_array()
	for i in range(CAPACITY):
		var index: int = int(array.call("append_cell", 0, Vector2(float(i) * 20.0, 0.0), 0.2, 0))
		_check("fill must succeed at slot %d" % i, index == i, "got %d" % index)
	var overflow: int = int(array.call("append_cell", 0, Vector2.ZERO, 0.2, 0))
	_check("full capacity must reject", overflow == -1, "got %d" % overflow)
	_check("size must stop at capacity", int(array.call("size")) == CAPACITY,
		"size=%d" % int(array.call("size")))
	_check("alive must equal capacity", int(array.call("alive_count")) == CAPACITY,
		"alive=%d" % int(array.call("alive_count")))
	_check("has_free_slot must be false when full", not bool(array.call("has_free_slot")))

func _check_reuse_is_lifo() -> void:
	var array: RefCounted = _make_array()
	for i in range(CAPACITY):
		array.call("append_cell", 0, Vector2.ZERO, 0.2, 0)
	array.call("remove_cell", 1)
	array.call("remove_cell", 3)
	_check("free stack holds both released slots",
		(array.get("free_slots") as PackedInt32Array).size() == 2,
		"free=%s" % str(array.get("free_slots")))
	var first: int = int(array.call("append_cell", 0, Vector2.ZERO, 0.2, 0))
	var second: int = int(array.call("append_cell", 0, Vector2.ZERO, 0.2, 0))
	# 后进先出：先还 1 再还 3 → 先复用 3，再复用 1。
	_check("reuse must be LIFO (first)", first == 3, "got %d" % first)
	_check("reuse must be LIFO (second)", second == 1, "got %d" % second)
	_check("size must not grow on reuse", int(array.call("size")) == CAPACITY,
		"size=%d" % int(array.call("size")))
	_check("alive back to capacity", int(array.call("alive_count")) == CAPACITY,
		"alive=%d" % int(array.call("alive_count")))
	_check("free stack drained", (array.get("free_slots") as PackedInt32Array).is_empty())

func _check_reused_slot_is_clean() -> void:
	var array: RefCounted = _make_array()
	array.call("append_cell", 0, Vector2.ZERO, 0.2, 0)
	# 把槽位 0 写脏，再删掉，验证复用后全部回到缺省值。
	array.call("set_cell_phenotype", 0, 1.7, 1.9, Color(0.1, 0.2, 0.3))
	array.call("set_cell_mode", 0, 5, 3)
	array.call("set_cell_telomere", 0, 7)
	array.call("set_division_tick", 0, 1234)
	array.call("set_orientation", 0, 1.234)
	array.call("set_energy_radius_scale", 0, 0.4)
	array.call("remove_cell", 0)
	var reused: int = int(array.call("append_cell", 2, Vector2(5.0, 6.0), 0.11, 3))
	_check("dirty slot must be reused", reused == 0, "got %d" % reused)
	_check("energy must be the new value", absf(float(array.get("cell_energy")[0]) - 0.11) < 0.0001,
		"energy=%f" % float(array.get("cell_energy")[0]))
	_check("type must be the new value", int(array.get("cell_type")[0]) == 3)
	_check("org id must be the new value", int(array.get("cell_org_id")[0]) == 2)
	_check("position must be the new value",
		Vector2(array.get("cell_pos_x")[0], array.get("cell_pos_y")[0]).is_equal_approx(Vector2(5.0, 6.0)))
	_check("prev must equal new position (zero velocity)",
		absf(float(array.get("cell_prev_x")[0]) - 5.0) < 0.0001)
	_check("link count must reset", int(array.get("cell_link_count")[0]) == 0)
	_check("mode must reset", int(array.call("get_mode", 0)) == 0)
	_check("telomere must reset", int(array.call("get_telomere", 0)) == -1)
	_check("division tick must reset", int(array.call("get_division_tick", 0)) == -2)
	_check("orientation must reset", absf(float(array.call("get_orientation", 0))) < 0.0001)
	_check("radius scale must reset", absf(float(array.call("get_radius_scale", 0)) - 1.0) < 0.0001)
	_check("colour override must reset", absf(float(array.get("cell_color_r")[0]) + 1.0) < 0.0001)

func _check_division_after_death() -> void:
	var array: RefCounted = _make_array()
	for i in range(CAPACITY):
		array.call("append_cell", 0, Vector2(float(i) * 20.0, 0.0), 0.3, 0)
	var blocked: int = int(array.call("divide_cell", 0, 0.0, 1.0))
	_check("division must be blocked when slots are exhausted", blocked == -1, "got %d" % blocked)
	array.call("remove_cell", 2)
	var child: int = int(array.call("divide_cell", 0, 0.0, 1.0))
	_check("division must resume after a slot is freed", child == 2, "got %d" % child)
	_check("size must not grow on reused division", int(array.call("size")) == CAPACITY,
		"size=%d" % int(array.call("size")))
	_check("alive restored to capacity", int(array.call("alive_count")) == CAPACITY,
		"alive=%d" % int(array.call("alive_count")))
	_check("child energy must be half the parent", absf(float(array.get("cell_energy")[child]) - 0.15) < 0.0001,
		"child=%f" % float(array.get("cell_energy")[child]))
