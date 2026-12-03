extends RefCounted
## v0.90.0：食物实体摄取（Cell Lab 的 `Food[]` 方法）。
##
## Cell Lab 的食物是**离散、有限**的颗粒：细胞接触时把颗粒质量吃进能量，吃完就没了。
## 本项目此前把能量真相放在营养场（每 tick 注入 1.1 单位，约等于 1400 个细胞的饭量），
## 于是吞噬细胞等于在无限自助餐上，必然指数繁殖。本模块把「吃」搬到颗粒上。
##
## 确定性：食物按 index 升序遍历；细胞邻居来自 `CellPhysics.build_spatial_hash`
## （按 cell_index 升序插入），同一个食物被多个细胞争抢时先到先得。
## 纯静态，RefCounted 无 class_name，调用方 preload。

const CELL_TYPE_ZYGOTE: int = 0
const CELL_TYPE_PHAGOCYTE: int = 6
const INTENT_STRIDE: int = 6
const FEEDING_INTENT_INDEX: int = 3

## 返回 { "gains": PackedFloat32Array（每细胞本 tick 从食物得到的能量）, "eaten": int }
static func apply(cells: RefCounted, food_store: RefCounted, physics: Script, dt: float,
		heterotrophic_rate: float, phagocyte_scale: float, reach: float) -> Dictionary:
	var result: Dictionary = {"gains": PackedFloat32Array(), "eaten": 0}
	if cells == null or food_store == null or physics == null or dt <= 0.0:
		return result
	var food_count: int = int(food_store.call("active_count"))
	if food_count <= 0:
		return result
	var cell_count: int = int(cells.call("size"))
	if cell_count <= 0:
		return result
	var alive: PackedByteArray = cells.get("cell_alive")
	var types: PackedByteArray = cells.get("cell_type")
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var intents: PackedFloat32Array = cells.get("behavior_intents")

	# 每细胞本 tick 还能吃多少。异养型才非零；其余类型不碰食物。
	var demands: PackedFloat32Array = PackedFloat32Array()
	demands.resize(cell_count)
	demands.fill(0.0)
	var any_eater: bool = false
	for cell_index in range(cell_count):
		if alive[cell_index] == 0:
			continue
		var cell_type: int = int(types[cell_index])
		if cell_type != CELL_TYPE_ZYGOTE and cell_type != CELL_TYPE_PHAGOCYTE:
			continue
		# 输出[3]（吞噬）放大摄食速率：与旧版场摄取同式 `(1 + clamp(intent,0,1))`。
		# 否则这个输出在「改吃颗粒」之后就彻底没有作用了。
		var feeding_boost: float = 1.0
		var intent_index: int = cell_index * INTENT_STRIDE + FEEDING_INTENT_INDEX
		if intent_index >= 0 and intent_index < intents.size():
			var intent: float = float(intents[intent_index])
			if intent > 0.0:
				feeding_boost += minf(intent, 1.0)
		var base_rate: float = heterotrophic_rate * dt
		if cell_type == CELL_TYPE_PHAGOCYTE:
			base_rate *= phagocyte_scale
		demands[cell_index] = base_rate * feeding_boost
		any_eater = true
	if not any_eater:
		return result

	var gains: PackedFloat32Array = PackedFloat32Array()
	gains.resize(cell_count)
	gains.fill(0.0)
	var buckets: Dictionary = physics.call("build_spatial_hash", cells) as Dictionary
	if buckets.is_empty():
		return result
	var cell_size: float = float(physics.get_script_constant_map().get("SPATIAL_HASH_CELL_SIZE", 16.0))
	var reach_sq: float = reach * reach
	var eaten: int = 0

	for food_index in range(food_count):
		var mass: float = float(food_store.call("get_mass", food_index))
		if mass <= 0.0:
			continue
		var position: Vector2 = food_store.call("get_position", food_index) as Vector2
		var base_x: int = floori(position.x / cell_size)
		var base_y: int = floori(position.y / cell_size)
		var remaining: float = mass
		for offset_y in range(-1, 2):
			if remaining <= 0.0:
				break
			for offset_x in range(-1, 2):
				if remaining <= 0.0:
					break
				var key: Vector2i = Vector2i(base_x + offset_x, base_y + offset_y)
				if not buckets.has(key):
					continue
				var cell_buckets: Array = buckets[key] as Array
				for sub_index in range(cell_buckets.size()):
					var sub_bucket: Array = cell_buckets[sub_index] as Array
					for cell_index_value in sub_bucket:
						if remaining <= 0.0:
							break
						var cell_index: int = int(cell_index_value)
						var want: float = float(demands[cell_index])
						if want <= 0.0:
							continue
						var dx: float = pos_x[cell_index] - position.x
						var dy: float = pos_y[cell_index] - position.y
						if dx * dx + dy * dy > reach_sq:
							continue
						var taken: float = float(food_store.call("drain", food_index, minf(remaining, want)))
						if taken <= 0.0:
							continue
						remaining -= taken
						demands[cell_index] = want - taken
						gains[cell_index] = float(gains[cell_index]) + taken
						eaten += 1
	result["gains"] = gains
	result["eaten"] = eaten
	return result
