extends RefCounted
## Fixed-step cell integration and elastic-link constraints.

const DAMPING: float = 0.98
const CONSTRAINT_ITERATIONS: int = 2
const COLLISION_ITERATIONS: int = 6
## v0.47.0：单轮软弹力碰撞每对推开的穿透比例。1.0 = 每 tick 消除一半穿透，
## 剩余由后续 tick 松弛（Cell Lab 手感：轻微重叠、不硬吸附）。
const COLLISION_SOFTNESS: float = 1.0
## v0.62.0：接触力模型的刚度系数。力取 Cell Lab `CellWorld` 的 `d50` 形式
## （`(-s+r1-r2)(-s-r1+r2)(-s+r1+r2)(s+r1+r2)/s²`，量纲 长度²，相切 2r 处恰为 0），
## 再除以 `(0.5/k1 + 0.5/k2) · s` 并按质量 ∝ scale² 分配。这个系数决定「被压多深才回弹」：
## 太大像硬球、太小会互相穿过。标定方法是 `LinkContactProbe` 的 p10 与
## `CollisionSoftProbe` 的 `max_pen`，两者同时落在旧位置投影的量级附近。
const CONTACT_STIFFNESS: float = 1.0
## v0.64.0：角速度与接触切向速度的耦合强度（每 tick 向「滚动无滑」目标靠拢的比例）。
const SPIN_COUPLING: float = 0.15
## v0.64.0：角速度每 tick 的保留比例（与平动 DAMPING 独立，转动衰减更快）。
const SPIN_DAMPING: float = 0.96
## v0.68.0：单 tick 位移上限（单位：细胞半径）。接触力在深重叠时 `d50/s` 会发散
## （分裂出生距 0.2r 时尤其明显），冲量能把细胞一 tick 推出几十个半径、位置变 inf，
## 进而被皿壁投影钳到中心并「吸住」邻居。这个上限把速度钉在物理可解释的量级。
const MAX_STEP_RADIUS_RATIO: float = 1.0
## v0.75.0：上一次 `project_to_dish` 里「位置非有限 → 强制复位」的细胞数。
## 正常应为 0；持续 > 0 说明还有路径在把位置写成 NaN/inf。
static var last_reset_count: int = 0
## v0.76.0：本 tick 第一个被强制复位的细胞详情（cell / 原位置 / 原速度 / 半径倍率）。
## 用来定位「位置为什么会变成非有限值」—— 目前只有兜底没有源头。
static var last_reset_detail: Dictionary = {}
## v0.52.1：Cell Lab 连接的端点间隙比例。`CellWorld` 连接求解里
## `d16 = min(r_a, r_b) * 0.4`，端点位于「中心 + (r − d16 + link.l) 沿 `朝向 + 局部角`」，
## 两端点重合时中心距 = r_a + r_b − 0.8·min(r_a, r_b) + 2·link_l。
## v0.59.0 起位置约束直接用这个值当**中心距静止目标**（不再走端点距，端点距有退化分支）。
const LINK_GAP_RATIO: float = 0.4
## v0.58.0：**此前把 Cell Lab 静息距公式里的 `2·link_l` 整项丢掉了**。
## 源码静息距 = `r_a + r_b − 0.8·min + 2·link_l`，其中 `link_l` 是连接自身长度
## （`Link.l`，建连时由 `Cell.a(5) = Gene.v[5]` 写入，钳制区间 `[0, 0.01]`，
## 细胞基准半径 `Cell.a = sqrt(1.8e-4) ≈ 0.0134`，所以 `link_l / r ∈ [0, 0.75]`）。
##
## v0.59.0 重新定值 —— 关键是**Cell Lab 的静止距不等于平衡距**：
## 连接力把细胞拉向 `1.2r`（`link_l = 0` 时），同时**接触斥力（∝ 相交弦长²，即相交面积）
## 把任意两个重叠的细胞推开，包括已连接的**。按源码两式联立（默认基因 `a(6) = 1`）
## 解得等半径两细胞的平衡在 **≈1.5r**，这就是官方截图里「两个细胞压在一起、
## 接触面被共享弦切平」的形态。
##
## 本项目连接对**跳过接触**（接触是位置投影而不是力，两套约束会互相顶，见 v0.55.0），
## 因此不能靠联立得到平衡，只能把连接静息距直接取在平衡值上：`0.15 → 1.5r`。
## 想更松/更紧只改这一个数；`0.4` 会得到 2r（表面相切、完全没有接触面）。
const LINK_LENGTH_RATIO: float = 0.15
## v0.52.1：连接从「刚性 PBD 投影」换成软弹簧。Cell Lab 的连接力是
## `f = Δ·d35·d36·d32 + 端点相对速度·d32`，其中 d35 让偏离越大越硬、d32 除以
## max(linkCount) 让连接多的细胞更软。这里用位置空间的等价形式表达同一组性质：
## 每轮只消除 `stiffness × hard × share` 比例的误差，而不是像旧实现那样每轮消除一半。
## `hard = 1 + gain·Δ²/(harden_ratio·rest)²` 对应 Cell Lab `d35 = 1 + 2Δ²/0.0036`，
## 其特征长度 0.06 约为 3 倍细胞半径。
const LINK_STIFFNESS: float = 0.55
const LINK_HARDEN_GAIN: float = 2.0
const LINK_HARDEN_RATIO: float = 2.5
## 端点相对速度阻尼：沿连接方向消减的相对速度比例（Cell Lab `(d29−d27)·d32`）。
const LINK_VELOCITY_DAMPING: float = 1.0
## v0.55.0：连接对朝向的约束强度。Cell Lab 用真实力矩 `cell.j`（有转动惯量），
## PBD 没有角动量，只能用小增益 + 单轮上限近似，否则「一根连接就把细胞朝向锁死」。
## 每轮把「臂指向对方端点」的角度误差消掉 `gain / max(linkCount)`。
const LINK_ROTATION_GAIN: float = 0.10
const LINK_ROTATION_MAX_STEP: float = 0.08
## v0.52.1：过拉伸自动断连。Cell Lab 在「两侧端点距 > 2·max(r)」时删掉连接对
## （`CellWorld` 约 1242 行）。端点距 = 中心距 − (arm_a + arm_b) = s − 1.2r（`link_l = 0`），
## 故等价于中心距 > 3.2r。
## v0.59.0：静止长度从 1.2r 改成 1.5r（平衡距），阈值同步改成 3.2r / 1.5r ≈ 2.13，
## 与 Cell Lab 的中心距阈值一致。旧值 2.4 对应 3.6r，比 Cell Lab 松一档。
## 阈值必须按**静止长度**而非直径来定，不能直接拿 r 的倍数写。
## 取 1.75（= 2.6r）会在分裂瞬间误断（实测 `no_behavior_d0` 32 细胞丢 2 条连接）。
## <= 0 关闭撕裂。
const LINK_TEAR_RATIO: float = 2.13
const SPATIAL_HASH_CELL_SIZE: float = 64.0
const SPATIAL_HASH_SOFT_LIMIT: int = 16
## v0.30.0：扁平哈希键偏移。坐标经 64 单位取整后远小于该范围，int64 不会溢出。
const FLAT_KEY_OFFSET: int = 1000000
const FLAT_KEY_SPAN: int = 2000001

static func project_to_dish(cells: RefCounted, center: Vector2, radius: float, normal_damping: float, radius_scales: PackedFloat32Array = PackedFloat32Array(), base_radius: float = 0.0,
		vel_x: PackedFloat64Array = PackedFloat64Array(),
		vel_y: PackedFloat64Array = PackedFloat64Array()) -> int:
	if cells == null or radius <= 0.0 or normal_damping < 0.0 or normal_damping > 1.0:
		return -1
	var count: int = int(cells.call("size"))
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var prev_x: PackedFloat64Array = cells.get("cell_prev_x")
	var prev_y: PackedFloat64Array = cells.get("cell_prev_y")
	var alive: PackedByteArray = cells.get("cell_alive")
	# v0.68.0：显式速度模型下必须反射 `cell_vel`，只改 `prev` 对物理无效 ——
	# 撞墙后速度仍指向墙外，细胞被永久压在边界上（贴墙不动）。
	var use_vel: bool = vel_x.size() >= count and vel_y.size() >= count
	var projected: int = 0
	last_reset_count = 0
	last_reset_detail = {}
	for cell_index in range(count):
		if alive[cell_index] == 0:
			continue
		var scale: float = float(radius_scales[cell_index]) if cell_index < radius_scales.size() else 1.0
		var effective_radius: float = maxf(1.0, radius - base_radius * (scale - 1.0))
		# v0.81.0：半径本身非有限（`cell_radius_baseline` / `scale` 变脏）会让
		# `boundary = center + normal*NaN`，**连下面的「复位」也会写 NaN**（复位距离同样乘它）。
		# 钳回皿半径，保证这条路只产出有限值。
		if not is_finite(effective_radius):
			effective_radius = maxf(1.0, radius)
		var px_value: float = float(pos_x[cell_index])
		var py_value: float = float(pos_y[cell_index])
		var offset: Vector2 = Vector2(px_value, py_value) - center
		var length_squared: float = offset.length_squared()
		# v0.68.0：数值保护。速度爆炸会让位置变成 inf/NaN，此时 `length_squared` 也是 inf/NaN，
		# 下面的 `<= r²` 判据为 false 进入分支，而 `normalized()` 对 inf/NaN 会退化成 (0,0)，
		# 于是 `boundary = center` —— 细胞被钳在**正中心**，且速度仍爆炸，邻居被它吸住。
		if not is_finite(length_squared):
			# v0.75.0：复位位置必须**均匀铺满整个皿**，不能落在固定半径上 ——
			# 固定半径 + 黄金角均匀角度 = 等间距点状圆环（用户视频里那条弧线就是这么来的）。
			# 面积均匀：`r = R·√u`，`u` 由 cell_index 派生的确定性伪随机给出（不引入 RNG）。
			var seed_value: float = float(cell_index) * 0.7548776662466927
			var u_radius: float = seed_value - floorf(seed_value)
			var u_angle: float = seed_value * 2.399963229728653
			var u_angle_frac: float = u_angle - floorf(u_angle)
			var reset_distance: float = effective_radius * sqrt(u_radius)
			pos_x[cell_index] = center.x + cos(u_angle_frac * TAU) * reset_distance
			pos_y[cell_index] = center.y + sin(u_angle_frac * TAU) * reset_distance
			prev_x[cell_index] = pos_x[cell_index]
			prev_y[cell_index] = pos_y[cell_index]
			if use_vel:
				vel_x[cell_index] = 0.0
				vel_y[cell_index] = 0.0
			projected += 1
			last_reset_count += 1
			if last_reset_detail.is_empty():
				last_reset_detail = {
					"cell": cell_index,
					"pos": Vector2(px_value, py_value),
					"vel": Vector2(float(vel_x[cell_index]), float(vel_y[cell_index])) if use_vel else Vector2.ZERO,
					"scale": scale,
					"length_squared": length_squared,
				}
			continue
		if length_squared <= effective_radius * effective_radius:
			continue
		var length: float = sqrt(length_squared)
		var normal: Vector2 = offset / length
		var boundary: Vector2 = center + normal * effective_radius
		var current_position: Vector2 = Vector2(px_value, py_value)
		var velocity: Vector2
		if use_vel:
			velocity = Vector2(float(vel_x[cell_index]), float(vel_y[cell_index]))
		else:
			velocity = current_position - Vector2(prev_x[cell_index], prev_y[cell_index])
		var normal_speed: float = velocity.dot(normal)
		var tangent_velocity: Vector2 = velocity - normal * normal_speed
		var reflected_velocity: Vector2 = tangent_velocity - normal * normal_speed * normal_damping
		pos_x[cell_index] = boundary.x
		pos_y[cell_index] = boundary.y
		if use_vel:
			vel_x[cell_index] = reflected_velocity.x
			vel_y[cell_index] = reflected_velocity.y
		var adjusted_previous: Vector2 = boundary - reflected_velocity
		prev_x[cell_index] = adjusted_previous.x
		prev_y[cell_index] = adjusted_previous.y
		projected += 1
	cells.set("cell_pos_x", pos_x)
	cells.set("cell_pos_y", pos_y)
	cells.set("cell_prev_x", prev_x)
	cells.set("cell_prev_y", prev_y)
	if use_vel:
		cells.set("cell_vel_x", vel_x)
		cells.set("cell_vel_y", vel_y)
	return projected

static func resolve_collisions(cells: RefCounted, cell_radius: float, radius_scales: PackedFloat32Array = PackedFloat32Array(), stiffnesses: PackedFloat32Array = PackedFloat32Array()) -> int:
	if cells == null or cell_radius <= 0.0:
		return -1
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var resolved: int = 0
	# 连锁碰撞需要多轮：A 被外细胞推进 B 后，单轮按旧 pairs 已无法再分离 A/B。
	# v0.30.0：pairs 改为扁平 PackedInt32Array（a,b 交替），每 3 轮用同一顺序重建；
	# 遍历顺序与旧的 Array[Vector2i] 完全一致，标量运算替掉临时 Vector2，状态 hash 不变。
	var pairs: PackedInt32Array = build_collision_pairs_flat(cells, cell_radius, radius_scales)
	for iteration in range(COLLISION_ITERATIONS):
		if iteration > 0 and iteration % 3 == 0:
			pairs = build_collision_pairs_flat(cells, cell_radius, radius_scales)
		var round_resolved: int = 0
		var max_correction: float = 0.0
		for pair_index in range(0, pairs.size(), 2):
			var a: int = pairs[pair_index]
			var b: int = pairs[pair_index + 1]
			var dx: float = pos_x[b] - pos_x[a]
			var dy: float = pos_y[b] - pos_y[a]
			var scale_a: float = float(radius_scales[a]) if a < radius_scales.size() else 1.0
			var scale_b: float = float(radius_scales[b]) if b < radius_scales.size() else 1.0
			var contact_distance: float = cell_radius * (scale_a + scale_b)
			var distance_squared: float = dx * dx + dy * dy
			# 远离接触的配对无需 sqrt；边界附近仍走原 sqrt 判定，逐位结果不变。
			if distance_squared > contact_distance * contact_distance + 0.000001:
				continue
			var distance: float = sqrt(distance_squared)
			if distance >= contact_distance:
				continue
			var normal_x: float = 1.0
			var normal_y: float = 0.0
			if distance > 0.000001:
				normal_x = dx / distance
				normal_y = dy / distance
			var stiffness: float = 1.0
			if a < stiffnesses.size() and b < stiffnesses.size():
				stiffness = clampf((float(stiffnesses[a]) + float(stiffnesses[b])) * 0.5, 0.25, 2.0)
			var correction: float = (contact_distance - distance) * 0.5 * stiffness
			pos_x[a] -= normal_x * correction
			pos_y[a] -= normal_y * correction
			pos_x[b] += normal_x * correction
			pos_y[b] += normal_y * correction
			round_resolved += 1
			max_correction = maxf(max_correction, correction)
		resolved += round_resolved
		if max_correction < 0.001:
			break
	cells.set("cell_pos_x", pos_x)
	cells.set("cell_pos_y", pos_y)
	return resolved

## v0.62.0：接触力模型（原生 `CellSpatial.accumulate_contact_forces` 的回退实现）。
## 返回 2N 交错数组，单位是「每 tick 的速度增量」（已除以质量）。
## 形式与 Cell Lab `CellWorld` 的 `d50` 一致：纯代数、无超越函数、相切 2r 处恰为 0。
## 已连接对两侧半径各缩 (gap − length)/2，使力在「连接静息距」归零。
## 与原生逐位一致的前提：遍历顺序（a 升序、bucket 内升序）、算式顺序、每次累加都转 float32。
static func accumulate_contact_forces(cells: RefCounted, cell_radius: float,
		contact_stiffness: float = CONTACT_STIFFNESS, dt: float = 1.0 / 60.0,
		link_gap_ratio: float = LINK_GAP_RATIO, link_length_ratio: float = LINK_LENGTH_RATIO,
		spin_coupling: float = 0.15) -> PackedFloat32Array:
	var forces: PackedFloat32Array = PackedFloat32Array()
	if cells == null or dt <= 0.0:
		return forces
	var count: int = int(cells.call("size"))
	forces.resize(count * 3)
	forces.fill(0.0)
	if count <= 0:
		return forces
	# 累加必须用 double：原生用 `std::vector<double>` 一次舍入，若这里每次写回 float32，
	# 会累积 ~1e-8 的偏差，240 tick 后 state hash 分叉（实测 tick=10 就开始不一致）。
	var acc: PackedFloat64Array = PackedFloat64Array()
	acc.resize(count * 3)
	acc.fill(0.0)
	# v0.64.0：第三分量是角速度增量（滚动无滑松弛）。
	var prev_x: PackedFloat64Array = cells.get("cell_prev_x")
	var prev_y: PackedFloat64Array = cells.get("cell_prev_y")
	var spins: PackedFloat64Array = cells.get("cell_spin")
	var use_spin: bool = prev_x.size() >= count and prev_y.size() >= count and spins.size() >= count
	var spin_gain: float = spin_coupling if spin_coupling > 0.0 else 0.15
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var alive: PackedByteArray = cells.get("cell_alive")
	var radius_scales: PackedFloat32Array = cells.get("cell_radius_scale")
	var stiffnesses: PackedFloat32Array = cells.get("cell_stiffness")
	var link_a: PackedInt32Array = cells.get("link_cell_a")
	var link_b: PackedInt32Array = cells.get("link_cell_b")
	var linked: Dictionary = {}
	for link_index in range(link_a.size()):
		var la: int = link_a[link_index]
		var lb: int = link_b[link_index]
		if la < 0 or lb < 0 or la >= count or lb >= count or la == lb:
			continue
		linked[mini(la, lb) * count + maxi(la, lb)] = true
	var effective_cell_size: float = 0.0
	for i in range(count):
		if alive[i] == 0 or i >= radius_scales.size():
			continue
		var scale_value: float = float(radius_scales[i])
		if scale_value > effective_cell_size:
			effective_cell_size = scale_value
	if effective_cell_size <= 0.0:
		effective_cell_size = 1.0
	effective_cell_size = 2.0 * cell_radius * effective_cell_size
	if effective_cell_size < 1.0:
		effective_cell_size = 1.0
	var buckets: Dictionary = {}
	for i in range(count):
		if alive[i] == 0:
			continue
		var cell_x: int = floori(pos_x[i] / effective_cell_size)
		var cell_y: int = floori(pos_y[i] / effective_cell_size)
		var key: int = _flat_key(cell_x, cell_y)
		if not buckets.has(key):
			buckets[key] = PackedInt32Array()
		var bucket: PackedInt32Array = buckets[key]
		bucket.append(i)
		buckets[key] = bucket
	var k_contact: float = contact_stiffness if contact_stiffness > 0.0 else 1.0
	var shrink_ratio: float = (link_gap_ratio - link_length_ratio) * 0.5
	for a in range(count):
		if alive[a] == 0:
			continue
		var cell_x_a: int = floori(pos_x[a] / effective_cell_size)
		var cell_y_a: int = floori(pos_y[a] / effective_cell_size)
		var scale_a: float = float(radius_scales[a]) if a < radius_scales.size() else 1.0
		var mass_a: float = scale_a * scale_a
		# v0.78.0：自身位置非有限时跳过，否则会给所有邻居注入 NaN。
		if not is_finite(pos_x[a]) or not is_finite(pos_y[a]):
			continue
		for offset_y in range(-1, 2):
			for offset_x in range(-1, 2):
				var key_a: int = _flat_key(cell_x_a + offset_x, cell_y_a + offset_y)
				if not buckets.has(key_a):
					continue
				var bucket_a: PackedInt32Array = buckets[key_a]
				for b in bucket_a:
					if b <= a:
						continue
					var scale_b: float = float(radius_scales[b]) if b < radius_scales.size() else 1.0
					var r1: float = cell_radius * scale_a
					var r2: float = cell_radius * scale_b
					if linked.has(a * count + b):
						var min_radius: float = minf(r1, r2)
						var delta: float = shrink_ratio * min_radius
						r1 -= delta
						r2 -= delta
						if r1 < 0.000001 or r2 < 0.000001:
							continue
					var dx: float = pos_x[b] - pos_x[a]
					var dy: float = pos_y[b] - pos_y[a]
					var s2: float = dx * dx + dy * dy
					# v0.78.0：先挡 NaN —— NaN 比较恒 false，下面两个判据对 NaN 都不成立，
					# 代码会继续算并生成 NaN 力、传染给邻居。
					if not is_finite(s2):
						continue
					var sum_radius: float = r1 + r2
					if s2 >= sum_radius * sum_radius or s2 <= 1e-12:
						continue
					var s: float = sqrt(s2)
					# v0.80.0：把 Heron 式钳进有效域 |r1−r2| ≤ s ≤ r1+r2。一圆完全含于另一圆时
					# 弦长不存在，直接算会得到负的 d50 甚至 -inf。
					var diff_radius: float = absf(r1 - r2)
					var s_valid: float = diff_radius if s < diff_radius else s
					var d50: float = ((-s_valid + r1 - r2) * (-s_valid - r1 + r2) * (-s_valid + r1 + r2) * (s_valid + r1 + r2)) / (s_valid * s_valid)
					var k1: float = 1.0
					var k2: float = 1.0
					if a < stiffnesses.size():
						k1 = clampf(float(stiffnesses[a]), 0.25, 2.0)
					if b < stiffnesses.size():
						k2 = clampf(float(stiffnesses[b]), 0.25, 2.0)
					# v0.80.0：分母从 `s` 改为 `max(s, 0.05·(r1+r2))` —— 原式 `/s` 在 s→0 时按 1/s
					# 发散。钳制点取 5% 相切距（= 0.1r），**低于分裂出生距 0.2r**，所以分裂弹开的
					# 推力与旧版一致；只有近乎完全重合的病态重叠才封顶，力因此有界。
					var s_denom: float = s_valid if s_valid > sum_radius * 0.05 else sum_radius * 0.05
					var raw_magnitude: float = (d50 * k_contact) / ((0.5 / k1) + (0.5 / k2)) / s_denom * dt
					var impulse_cap: float = cell_radius * 2.0 if cell_radius > 0.0 else 1.0
					var magnitude: float = minf(raw_magnitude, impulse_cap)
					var nx: float = dx / s
					var ny: float = dy / s
					var mass_b: float = scale_b * scale_b
					acc[a * 3 + 0] = acc[a * 3 + 0] - (nx * magnitude / mass_a)
					acc[a * 3 + 1] = acc[a * 3 + 1] - (ny * magnitude / mass_a)
					acc[b * 3 + 0] = acc[b * 3 + 0] + (nx * magnitude / mass_b)
					acc[b * 3 + 1] = acc[b * 3 + 1] + (ny * magnitude / mass_b)
					if use_spin:
						var rvx: float = (pos_x[b] - prev_x[b]) - (pos_x[a] - prev_x[a])
						var rvy: float = (pos_y[b] - prev_y[b]) - (pos_y[a] - prev_y[a])
						var v_tan: float = rvx * (-ny) + rvy * nx
						# 滚动无滑：a 的接触点在 +n 侧、b 在 −n 侧，符号相反。
						var target_a: float = (v_tan / r1) if r1 > 0.000001 else 0.0
						var target_b: float = (-v_tan / r2) if r2 > 0.000001 else 0.0
						acc[a * 3 + 2] = acc[a * 3 + 2] + (target_a - float(spins[a])) * spin_gain
						acc[b * 3 + 2] = acc[b * 3 + 2] + (target_b - float(spins[b])) * spin_gain
	for i in range(count * 3):
		forces[i] = acc[i]
	return forces

## v0.47.0：Cell Lab 式单轮软弹力碰撞（原生 `CellSpatial.resolve_collisions_soft` 的回退实现）。
## 与 resolve_collisions 的差别：单轮、不迭代、不物化 pairs、先比平方再开方、
## 每对只推开穿透深度的一部分（softness），剩余穿透留到后续 tick 松弛。
## 必须与 C++ 版本逐位同序，否则 NativeParityProbe 的 native/CPU 对照会漂移：
##   - contact 用 cell_radius * (scale_a + scale_b)，不要拆成两次乘法；
##   - cell_size <= 0 时按存活细胞最大半径倍率推导，公式与 C++ 完全一致；
##   - 修正量顺序固定为 penetration * 0.5 * stiffness * softness。
static func resolve_collisions_soft(cells: RefCounted, cell_radius: float, radius_scales: PackedFloat32Array = PackedFloat32Array(), stiffnesses: PackedFloat32Array = PackedFloat32Array(), cell_size: float = 0.0, softness: float = 1.0) -> int:
	if cells == null or cell_radius <= 0.0:
		return -1
	var count: int = int(cells.call("size"))
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var alive: PackedByteArray = cells.get("cell_alive")
	var effective_cell_size: float = cell_size
	if effective_cell_size <= 0.0:
		var max_scale: float = 0.0
		for i in range(count):
			if alive[i] == 0 or i >= radius_scales.size():
				continue
			var s: float = float(radius_scales[i])
			if s > max_scale:
				max_scale = s
		if max_scale <= 0.0:
			max_scale = 1.0
		effective_cell_size = 2.0 * cell_radius * max_scale
		if effective_cell_size < 1.0:
			effective_cell_size = 1.0
	var soft: float = clampf(softness, 0.0, 1.0)
	# v0.59.0：连接对的静止距 = 1.5r，落在接触距 2r 之内，所以这条豁免仍然必要 ——
	# 我们的接触是**位置投影**（单遍推开穿透的 50%），而 Cell Lab 的接触是**力**（∝ 相交面积，
	# 在 2r 处平滑归零）。位置投影和连接弹簧同时作用会互相顶，力模型才能共存。
	var link_a: PackedInt32Array = cells.get("link_cell_a")
	var link_b: PackedInt32Array = cells.get("link_cell_b")
	var linked: Dictionary = {}
	for link_index in range(link_a.size()):
		var la: int = link_a[link_index]
		var lb: int = link_b[link_index]
		if la < 0 or lb < 0 or la >= count or lb >= count or la == lb:
			continue
		linked[mini(la, lb) * count + maxi(la, lb)] = true
	# 固定网格（与 C++ GridBuckets 的桶内插入序一致：cell_index 升序）。
	var buckets: Dictionary = {}
	for i in range(count):
		if alive[i] == 0:
			continue
		var key: int = _flat_key(floori(pos_x[i] / effective_cell_size), floori(pos_y[i] / effective_cell_size))
		if not buckets.has(key):
			buckets[key] = PackedInt32Array()
		var bucket: PackedInt32Array = buckets[key]
		bucket.append(i)
		buckets[key] = bucket
	var resolved: int = 0
	for a in range(count):
		if alive[a] == 0:
			continue
		var cell_x: int = floori(pos_x[a] / effective_cell_size)
		var cell_y: int = floori(pos_y[a] / effective_cell_size)
		var scale_a: float = float(radius_scales[a]) if a < radius_scales.size() else 1.0
		for offset_y in range(-1, 2):
			for offset_x in range(-1, 2):
				var key: int = _flat_key(cell_x + offset_x, cell_y + offset_y)
				if not buckets.has(key):
					continue
				var bucket: PackedInt32Array = buckets[key]
				for b in bucket:
					if b <= a:
						continue
					var b_in_bucket: int = int(b)
					var scale_b: float = float(radius_scales[b_in_bucket]) if b_in_bucket < radius_scales.size() else 1.0
					var radius_a: float = cell_radius * scale_a
					var radius_b: float = cell_radius * scale_b
					# v0.61.0：与原生同口径 —— 已连接对的目标距离取「连接静息距」，
					# 不是跳过接触。跳过会让连接对压到静息距 53%，共享弦切得太深。
					var contact: float = radius_a + radius_b
					if linked.has(a * count + b_in_bucket):
						var min_radius: float = minf(radius_a, radius_b)
						contact = radius_a + radius_b - 2.0 * LINK_GAP_RATIO * min_radius \
							+ 2.0 * LINK_LENGTH_RATIO * min_radius
					var dx: float = pos_x[b_in_bucket] - pos_x[a]
					var dy: float = pos_y[b_in_bucket] - pos_y[a]
					var distance_squared: float = dx * dx + dy * dy
					if distance_squared >= contact * contact:
						continue
					var distance: float = sqrt(distance_squared)
					var normal_x: float = 1.0
					var normal_y: float = 0.0
					if distance > 0.000001:
						normal_x = dx / distance
						normal_y = dy / distance
					var stiffness: float = 1.0
					if a < stiffnesses.size() and b_in_bucket < stiffnesses.size():
						stiffness = clampf((float(stiffnesses[a]) + float(stiffnesses[b_in_bucket])) * 0.5, 0.25, 2.0)
					var penetration: float = contact - distance
					var correction: float = penetration * 0.5 * stiffness * soft
					pos_x[a] -= normal_x * correction
					pos_y[a] -= normal_y * correction
					pos_x[b_in_bucket] += normal_x * correction
					pos_y[b_in_bucket] += normal_y * correction
					resolved += 1
	cells.set("cell_pos_x", pos_x)
	cells.set("cell_pos_y", pos_y)
	return resolved

static func step(cells: RefCounted, dt: float, cell_radius: float = 7.0,
		impulse_x: PackedFloat32Array = PackedFloat32Array(),
		impulse_y: PackedFloat32Array = PackedFloat32Array(),
		spin_impulse: PackedFloat32Array = PackedFloat32Array(),
		spin_damping: float = SPIN_DAMPING,
		vel_x: PackedFloat64Array = PackedFloat64Array(),
		vel_y: PackedFloat64Array = PackedFloat64Array()) -> void:
	if cells == null or dt <= 0.0:
		return
	var count: int = int(cells.call("size"))
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var prev_x: PackedFloat64Array = cells.get("cell_prev_x")
	var prev_y: PackedFloat64Array = cells.get("cell_prev_y")
	var alive: PackedByteArray = cells.get("cell_alive")
	# v0.62.0：接触力模型的冲量入口。空数组时与旧积分完全一致。
	var use_impulse: bool = impulse_x.size() >= count and impulse_y.size() >= count
	# v0.64.0：显式速度模型。`vel_x/vel_y` 非空时速度由行为步写、这里只积分位置。
	var use_velocity: bool = vel_x.size() >= count and vel_y.size() >= count
	for i in range(count):
		if alive[i] == 0:
			continue
		var x: float = pos_x[i]
		var y: float = pos_y[i]
		var vx: float = float(vel_x[i]) if use_velocity else (x - prev_x[i])
		var vy: float = float(vel_y[i]) if use_velocity else (y - prev_y[i])
		if use_impulse:
			vx += impulse_x[i]
			vy += impulse_y[i]
		vx *= DAMPING
		vy *= DAMPING
		# v0.70.0：先挡 NaN/inf 再钳制 —— `inf * 0 = NaN`，对溢出速度做 `vx *= shrink`
		# 会把速度变成 NaN，位置随后也是 NaN，皿壁投影只能把细胞复位到中心。
		if not is_finite(vx) or not is_finite(vy):
			vx = 0.0
			vy = 0.0
		var max_step: float = maxf(cell_radius * MAX_STEP_RADIUS_RATIO, 1e-6)
		var speed_squared: float = vx * vx + vy * vy
		if speed_squared > max_step * max_step:
			var shrink: float = max_step / sqrt(speed_squared)
			vx *= shrink
			vy *= shrink
		prev_x[i] = x
		prev_y[i] = y
		pos_x[i] = x + vx
		pos_y[i] = y + vy
		if use_velocity:
			vel_x[i] = vx
			vel_y[i] = vy
	cells.set("cell_pos_x", pos_x)
	cells.set("cell_pos_y", pos_y)
	cells.set("cell_prev_x", prev_x)
	cells.set("cell_prev_y", prev_y)
	if use_velocity:
		cells.set("cell_vel_x", vel_x)
		cells.set("cell_vel_y", vel_y)
	# v0.64.0：角速度积分。只有未连接细胞把 spin 写进朝向 —— 已连接细胞的朝向由连接
	# 端点几何约束（`link_local_a/b` 是相对朝向的），再叠独立旋转会与求解器打架。
	if spin_impulse.size() >= count:
		var spins: PackedFloat64Array = cells.get("cell_spin")
		var orientations: PackedFloat32Array = cells.get("cell_orientation")
		var link_counts: PackedByteArray = cells.get("cell_link_count")
		var damping_spin: float = clampf(spin_damping, 0.0, 1.0)
		for i in range(count):
			if alive[i] == 0 or i >= spins.size():
				continue
			var angular: float = (float(spins[i]) + float(spin_impulse[i])) * damping_spin
			# v0.81.0：角速度会写进 `cell_orientation`，而朝向进入连接几何与渲染旋转 ——
			# 非有限值必须挡在这里。
			if not is_finite(angular):
				angular = 0.0
			spins[i] = angular
			var free_cell: bool = (i >= link_counts.size()) or int(link_counts[i]) == 0
			if free_cell and i < orientations.size():
				var angle: float = float(orientations[i]) + angular
				var wrapped: float = fmod(angle, TAU)
				if wrapped < 0.0:
					wrapped += TAU
				orientations[i] = wrapped
		cells.set("cell_spin", spins)
		cells.set("cell_orientation", orientations)
	_solve_links(cells, count, cell_radius, use_velocity)

## 复用已构建的空间哈希查询邻居（避免每细胞重建哈希的 O(n²)）；buckets 由 build_spatial_hash 生成。
static func query_neighbors_cached(cells: RefCounted, cell_index: int, buckets: Dictionary) -> Array[int]:
	var neighbors: Array[int] = []
	if cells == null or cell_index < 0:
		return neighbors
	var count: int = int(cells.call("size"))
	if cell_index >= count:
		return neighbors
	var alive: PackedByteArray = cells.get("cell_alive")
	if alive[cell_index] == 0 or buckets.is_empty():
		return neighbors
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var cell_x: int = floori(pos_x[cell_index] / SPATIAL_HASH_CELL_SIZE)
	var cell_y: int = floori(pos_y[cell_index] / SPATIAL_HASH_CELL_SIZE)
	for offset_y in range(-1, 2):
		for offset_x in range(-1, 2):
			var key: Vector2i = Vector2i(cell_x + offset_x, cell_y + offset_y)
			if not buckets.has(key):
				continue
			for sub_bucket in buckets[key]:
				for neighbor_value in sub_bucket:
					var neighbor: int = int(neighbor_value)
					if neighbor != cell_index:
						neighbors.append(neighbor)
	neighbors.sort()
	return neighbors

static func query_neighbors(cells: RefCounted, cell_index: int) -> Array[int]:
	var neighbors: Array[int] = []
	if cells == null:
		return neighbors
	var count: int = int(cells.call("size"))
	if cell_index < 0 or cell_index >= count:
		return neighbors
	var alive: PackedByteArray = cells.get("cell_alive")
	if alive[cell_index] == 0:
		return neighbors
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var buckets: Dictionary = build_spatial_hash(cells)
	var cell_x: int = floori(pos_x[cell_index] / SPATIAL_HASH_CELL_SIZE)
	var cell_y: int = floori(pos_y[cell_index] / SPATIAL_HASH_CELL_SIZE)
	for offset_y in range(-1, 2):
		for offset_x in range(-1, 2):
			var key: Vector2i = Vector2i(cell_x + offset_x, cell_y + offset_y)
			if not buckets.has(key):
				continue
			for sub_bucket in buckets[key]:
				for neighbor_value in sub_bucket:
					var neighbor: int = int(neighbor_value)
					if neighbor != cell_index:
						neighbors.append(neighbor)
	neighbors.sort()
	return neighbors

static func build_collision_pairs(cells: RefCounted) -> Array[Vector2i]:
	var pairs: Array[Vector2i] = []
	if cells == null:
		return pairs
	var count: int = int(cells.call("size"))
	var alive: PackedByteArray = cells.get("cell_alive")
	var buckets: Dictionary = build_spatial_hash(cells)
	for a in range(count):
		if alive[a] == 0:
			continue
		var cell_x: int = floori(float(cells.get("cell_pos_x")[a]) / SPATIAL_HASH_CELL_SIZE)
		var cell_y: int = floori(float(cells.get("cell_pos_y")[a]) / SPATIAL_HASH_CELL_SIZE)
		for offset_y in range(-1, 2):
			for offset_x in range(-1, 2):
				var key: Vector2i = Vector2i(cell_x + offset_x, cell_y + offset_y)
				if not buckets.has(key):
					continue
				for sub_bucket in buckets[key]:
					for b_value in sub_bucket:
						var b: int = int(b_value)
						# 同个体细胞也参与分离：外部撞击会把细胞推入同簇，跳过自碰撞会造成视觉重叠。
						if b <= a:
							continue
						pairs.append(Vector2i(a, b))
	return pairs

static func build_spatial_hash(cells: RefCounted) -> Dictionary:
	var buckets: Dictionary = {}
	var count: int = int(cells.call("size"))
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var alive: PackedByteArray = cells.get("cell_alive")
	for cell_index in range(count):
		if alive[cell_index] == 0:
			continue
		var key: Vector2i = Vector2i(floori(pos_x[cell_index] / SPATIAL_HASH_CELL_SIZE), floori(pos_y[cell_index] / SPATIAL_HASH_CELL_SIZE))
		if not buckets.has(key):
			buckets[key] = [[]]
		var cell_buckets: Array = buckets[key]
		if cell_buckets[cell_buckets.size() - 1].size() >= SPATIAL_HASH_SOFT_LIMIT:
			cell_buckets.append([])
		cell_buckets[cell_buckets.size() - 1].append(cell_index)
		buckets[key] = cell_buckets
	return buckets

## v0.30.0：Cell Lab 式扁平空间哈希。整数键替代 Vector2i，桶内是单个 PackedInt32Array，
## 插入顺序与旧「Array of 16-size sub-buckets」完全一致，因此渲染/碰撞的遍历顺序不变。
static func _flat_key(cell_x: int, cell_y: int) -> int:
	return (cell_x + FLAT_KEY_OFFSET) * FLAT_KEY_SPAN + (cell_y + FLAT_KEY_OFFSET)

static func build_spatial_hash_flat(cells: RefCounted) -> Dictionary:
	var buckets: Dictionary = {}
	if cells == null:
		return buckets
	var count: int = int(cells.call("size"))
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var alive: PackedByteArray = cells.get("cell_alive")
	for cell_index in range(count):
		if alive[cell_index] == 0:
			continue
		var key: int = _flat_key(
			floori(pos_x[cell_index] / SPATIAL_HASH_CELL_SIZE),
			floori(pos_y[cell_index] / SPATIAL_HASH_CELL_SIZE)
		)
		if not buckets.has(key):
			buckets[key] = PackedInt32Array()
		var bucket: PackedInt32Array = buckets[key]
		bucket.append(cell_index)
		buckets[key] = bucket
	return buckets

## 与 query_neighbors_cached 等价：3×3 邻域 + 排序；返回扁平数组，避免每细胞 Array 分配。
static func query_neighbors_flat(cells: RefCounted, cell_index: int, buckets: Dictionary) -> PackedInt32Array:
	var neighbors: PackedInt32Array = PackedInt32Array()
	if cells == null or cell_index < 0 or buckets.is_empty():
		return neighbors
	var count: int = int(cells.call("size"))
	if cell_index >= count:
		return neighbors
	var alive: PackedByteArray = cells.get("cell_alive")
	if alive[cell_index] == 0:
		return neighbors
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var cell_x: int = floori(pos_x[cell_index] / SPATIAL_HASH_CELL_SIZE)
	var cell_y: int = floori(pos_y[cell_index] / SPATIAL_HASH_CELL_SIZE)
	for offset_y in range(-1, 2):
		for offset_x in range(-1, 2):
			var key: int = _flat_key(cell_x + offset_x, cell_y + offset_y)
			if not buckets.has(key):
				continue
			var bucket: PackedInt32Array = buckets[key]
			for neighbor in bucket:
				if neighbor != cell_index:
					neighbors.append(neighbor)
	neighbors.sort()
	return neighbors

## 与 build_collision_pairs 顺序完全一致（桶遍历顺序，不排序），但写入扁平 PackedInt32Array。
static func build_collision_pairs_flat(cells: RefCounted, cell_radius: float = 0.0, radius_scales: PackedFloat32Array = PackedFloat32Array(), buckets: Dictionary = {}) -> PackedInt32Array:
	var pairs: PackedInt32Array = PackedInt32Array()
	if cells == null:
		return pairs
	var flat_buckets: Dictionary = buckets if not buckets.is_empty() else build_spatial_hash_flat(cells)
	var count: int = int(cells.call("size"))
	var alive: PackedByteArray = cells.get("cell_alive")
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	## v0.30.0：只剔除「远到 6 轮修正也不可能相碰」的候选对（距离 > 2×接触距离），
	## 保留下来的对仍按原桶遍历顺序输出。连锁重叠靠这些近邻对求解，hash 不变。
	for a in range(count):
		if alive[a] == 0:
			continue
		var cell_x: int = floori(pos_x[a] / SPATIAL_HASH_CELL_SIZE)
		var cell_y: int = floori(pos_y[a] / SPATIAL_HASH_CELL_SIZE)
		var ax: float = pos_x[a]
		var ay: float = pos_y[a]
		var contact_a: float = cell_radius * (float(radius_scales[a]) if a < radius_scales.size() else 1.0)
		for offset_y in range(-1, 2):
			for offset_x in range(-1, 2):
				var key: int = _flat_key(cell_x + offset_x, cell_y + offset_y)
				if not flat_buckets.has(key):
					continue
				var bucket: PackedInt32Array = flat_buckets[key]
				for b in bucket:
					if b <= a:
						continue
					if cell_radius > 0.0:
						var dx: float = pos_x[b] - ax
						var dy: float = pos_y[b] - ay
						var scale_b: float = float(radius_scales[b]) if b < radius_scales.size() else 1.0
						var contact_distance: float = contact_a + cell_radius * scale_b
						if dx * dx + dy * dy > contact_distance * contact_distance * 4.0:
							continue
					pairs.append(a)
					pairs.append(b)
	return pairs

## v0.52.1：Cell Lab 语义的静止中心距 —— 两侧端点重合时的中心距。
## `CellWorld` 用 `d16 = min(r_a,r_b)*0.4` 作端点内缩量，端点位于
## 「中心 + (r − d16) 沿连接局部角方向」，故静止中心距 = r_a + r_b − 2·0.4·min。
static func link_rest_base(radius_a: float, radius_b: float) -> float:
	var min_radius: float = minf(radius_a, radius_b)
	return radius_a + radius_b - 2.0 * LINK_GAP_RATIO * min_radius + 2.0 * LINK_LENGTH_RATIO * min_radius

## v0.52.1：每 tick 由当前半径重新派生全部连接的静止长度（原生 `derive_link_rest_lengths` 的回退）。
## 半径随能量低通变化，而旧实现把 `link_rest_length` 在创建时写死 —— 细胞长大/缩小时连接长度不跟随，
## 群体被锁成刚性骨架。派生后 `link_rest_length` 是缓存，持久量只有 `link_offset`。
static func derive_link_rest_lengths(cells: RefCounted, cell_radius: float) -> void:
	if cells == null:
		return
	var scales: PackedFloat32Array = cells.get("cell_radius_scale")
	var link_a: PackedInt32Array = cells.get("link_cell_a")
	var link_b: PackedInt32Array = cells.get("link_cell_b")
	var offsets: PackedFloat32Array = cells.get("link_offset")
	var rest: PackedFloat32Array = cells.get("link_rest_length")
	var link_count: int = link_a.size()
	if rest.size() != link_count:
		rest.resize(link_count)
	if offsets.size() != link_count:
		offsets.resize(link_count)
	var scale_count: int = scales.size()
	for link_index in range(link_count):
		var a: int = link_a[link_index]
		var b: int = link_b[link_index]
		var radius_a: float = cell_radius * (float(scales[a]) if a >= 0 and a < scale_count else 1.0)
		var radius_b: float = cell_radius * (float(scales[b]) if b >= 0 and b < scale_count else 1.0)
		rest[link_index] = link_rest_base(radius_a, radius_b) + offsets[link_index]
	cells.set("link_rest_length", rest)

## 连接求解（对照 `CellWorld` 约 1170-1280 行）。两侧**局部角**在建连时按当时朝向写死
## （Cell Lab `Adink.c/.d`），于是细胞一转，臂跟着转 —— 连接因此对**朝向**产生约束。
## 旧实现只存世界角且求解器根本不读它，连接退化成纯距离弹簧，这就是「链条屈曲成团」的结构性根因。
##
## v0.59.0：位置部分约束的是**中心距**，不是端点距。
## Cell Lab 用「端点距」是因为它的端点重合解唯一（臂固定朝外、连接有长度）；我们照抄端点距时
## 出现了退化分支 —— 两臂朝外、两细胞中心重合时「端点距 = arm_a + arm_b」同样成立，弹簧判定
## 已到静止距，细胞却叠在同一个点上。中心距只有唯一解。朝向约束仍由反平行项负责。
## 位置部分是软弹簧 PBD（`stiffness * 硬化 * 连接数分摊`），旋转部分用小增益近似。
static func _solve_links(cells: RefCounted, cell_count: int, cell_radius: float = 7.0,
		use_velocity: bool = false) -> void:
	var pos_x: PackedFloat64Array = cells.get("cell_pos_x")
	var pos_y: PackedFloat64Array = cells.get("cell_pos_y")
	var prev_x: PackedFloat64Array = cells.get("cell_prev_x")
	var prev_y: PackedFloat64Array = cells.get("cell_prev_y")
	var alive: PackedByteArray = cells.get("cell_alive")
	var link_a: PackedInt32Array = cells.get("link_cell_a")
	var link_b: PackedInt32Array = cells.get("link_cell_b")
	var offsets: PackedFloat32Array = cells.get("link_offset")
	var link_counts: PackedByteArray = cells.get("cell_link_count")
	var orientations: PackedFloat32Array = cells.get("cell_orientation")
	var local_a: PackedFloat32Array = cells.get("link_local_a")
	var local_b: PackedFloat32Array = cells.get("link_local_b")
	# v0.65.0：连接阻尼作用在速度还是位置上，由**调用方**决定 ——
	# 不能从 `cells` 里有没有 `cell_vel_x` 推断：`PhysicsStepParityProbe` 构造的 CellArray
	# 带该数组但走的是旧路径，推断会让两条路径分叉（实测 495/2501 失败）。
	var vel_x: PackedFloat64Array = cells.get("cell_vel_x")
	var vel_y: PackedFloat64Array = cells.get("cell_vel_y")
	use_velocity = use_velocity and vel_x.size() >= cell_count and vel_y.size() >= cell_count
	var scales: PackedFloat32Array = cells.get("cell_radius_scale")
	var count: int = link_a.size()
	var base_radius: float = maxf(0.001, cell_radius)
	var scale_count: int = scales.size()
	for iteration in range(CONSTRAINT_ITERATIONS):
		for link_index in range(count):
			var a: int = link_a[link_index]
			var b: int = link_b[link_index]
			if a < 0 or b < 0 or a >= cell_count or b >= cell_count or alive[a] == 0 or alive[b] == 0:
				continue
			# 与原生一致：局部角缺失的连接整条跳过（正常路径下三者等长）。
			if link_index >= local_a.size() or link_index >= local_b.size():
				continue
			var radius_a: float = base_radius * (float(scales[a]) if a < scale_count else 1.0)
			var radius_b: float = base_radius * (float(scales[b]) if b < scale_count else 1.0)
			var gap: float = LINK_GAP_RATIO * minf(radius_a, radius_b)
			var link_length: float = LINK_LENGTH_RATIO * minf(radius_a, radius_b)
			var offset: float = float(offsets[link_index]) if link_index < offsets.size() else 0.0
			var arm_a: float = maxf(0.0, radius_a - gap + link_length + offset)
			var arm_b: float = maxf(0.0, radius_b - gap + link_length + offset)
			var count_a: int = int(link_counts[a]) if a < link_counts.size() else 1
			var count_b: int = int(link_counts[b]) if b < link_counts.size() else 1
			var max_count: int = maxi(1, maxi(count_a, count_b))
			# 旋转约束（Cell Lab `d41 = cross(arm_a, arm_b)` 的角弹簧）：两臂必须**反平行**，
			# 即 `dir_b == dir_a + π`。这一步与端点是否重合无关 —— 折叠时两臂端点恰好重合，
			# 若按「指向对方端点」求误差就会退化成无定义，折叠态因此没有恢复力。
			var err: float = wrapf(float(orientations[b]) + float(local_b[link_index]) \
				- float(orientations[a]) - float(local_a[link_index]) - PI, -PI, PI)
			var gain: float = LINK_ROTATION_GAIN / float(max_count)
			var step: float = clampf(err * 0.5 * gain, -LINK_ROTATION_MAX_STEP, LINK_ROTATION_MAX_STEP)
			orientations[a] = fposmod(float(orientations[a]) + step, TAU)
			orientations[b] = fposmod(float(orientations[b]) - step, TAU)
			# v0.59.0：位置约束改成**中心距**（v0.55–v0.58 约束的是端点距）。
			# 端点距约束有一个退化分支：两臂朝外时「端点距 = arm_a + arm_b」与「两细胞中心重合」
			# 同时成立 —— 弹簧判定已到静止距，细胞却叠在同一个点上。实测 104 条连接里 10% 掉到
			# 0.04~0.16 倍半径和，密排里就是「叠成一坨、分不开」。中心距约束只有唯一解，
			# 退化分支消失；朝向仍由上面的反平行约束负责。
			var dx: float = pos_x[b] - pos_x[a]
			var dy: float = pos_y[b] - pos_y[a]
			var distance: float = sqrt(dx * dx + dy * dy)
			# v0.81.0：非有限保护。`distance` 溢出成 inf 时 `inverse = 1/inf = 0`、
			# `nx = dx * 0`，而 `correction = inf`，`nx * correction = 0 * inf = NaN` ——
			# 一个异常坐标会顺着连接把 NaN 灌给所有相连细胞。
			if not is_finite(distance) or distance <= 0.000001:
				continue
			var rest: float = maxf(arm_a + arm_b, 0.000001)
			var error: float = distance - rest
			var feature: float = LINK_HARDEN_RATIO * rest
			var hard: float = 1.0 + LINK_HARDEN_GAIN * (error * error) / (feature * feature)
			var k: float = minf(LINK_STIFFNESS * hard / float(max_count), 0.9)
			var inverse: float = 1.0 / distance
			var nx: float = dx * inverse
			var ny: float = dy * inverse
			var correction: float = error * k * 0.5
			# v0.81.0：修正量非有限时跳过 —— 宁可这一 tick 不约束，也绝不写非有限位置。
			if not is_finite(correction):
				continue
			pos_x[a] += nx * correction
			pos_y[a] += ny * correction
			pos_x[b] -= nx * correction
			pos_y[b] -= ny * correction
	# 端点相对速度阻尼：Verlet 的 `pos - prev` 就是本 tick 速度，沿连接方向消减相对分量。
	# 质心不变（两端等量反向），与 Cell Lab 力模型里 `(d29 - d27) * d32` 同向同效。
	# v0.59.0：撕裂判据与位置约束一致，都用**中心距**（原来是端点距）。
	# 端点距判据在退化分支下永不触发，等于没有撕裂。
	var broken: PackedInt32Array = PackedInt32Array()
	for link_index in range(count):
		var a: int = link_a[link_index]
		var b: int = link_b[link_index]
		if a < 0 or b < 0 or a >= cell_count or b >= cell_count or alive[a] == 0 or alive[b] == 0:
			continue
		if link_index >= local_a.size() or link_index >= local_b.size():
			continue
		var radius_a: float = base_radius * (float(scales[a]) if a < scale_count else 1.0)
		var radius_b: float = base_radius * (float(scales[b]) if b < scale_count else 1.0)
		var gap: float = LINK_GAP_RATIO * minf(radius_a, radius_b)
		var link_length: float = LINK_LENGTH_RATIO * minf(radius_a, radius_b)
		var offset: float = float(offsets[link_index]) if link_index < offsets.size() else 0.0
		var arm_a: float = maxf(0.0, radius_a - gap + link_length + offset)
		var arm_b: float = maxf(0.0, radius_b - gap + link_length + offset)
		# v0.59.0：撕裂判据与位置约束一致，都用**中心距**（原来是端点距）。
		var dx: float = pos_x[b] - pos_x[a]
		var dy: float = pos_y[b] - pos_y[a]
		var distance: float = sqrt(dx * dx + dy * dy)
		var rest: float = arm_a + arm_b
		if LINK_TEAR_RATIO > 0.0 and rest > 0.000001 and distance > LINK_TEAR_RATIO * rest:
			broken.append(link_index)
			continue
		if distance <= 0.000001:
			continue
		var inverse: float = 1.0 / distance
		var nx: float = dx * inverse
		var ny: float = dy * inverse
		if use_velocity:
			# v0.65.0：按**速度**消相对速度。旧实现调位置，速度还在 → 下一 tick 继续推离，
			# 连接稳态因此比静息距大 15%。
			var rel_vx: float = float(vel_x[b]) - float(vel_x[a])
			var rel_vy: float = float(vel_y[b]) - float(vel_y[a])
			var along: float = (rel_vx * nx + rel_vy * ny) * LINK_VELOCITY_DAMPING * 0.5
			vel_x[a] = float(vel_x[a]) + nx * along
			vel_y[a] = float(vel_y[a]) + ny * along
			vel_x[b] = float(vel_x[b]) - nx * along
			vel_y[b] = float(vel_y[b]) - ny * along
		else:
			# 位置版保留 v0.52 的 0.12（旧路径的 rel_v 是整段位移，1.0 会过冲）。
			var rel_vx: float = (pos_x[b] - prev_x[b]) - (pos_x[a] - prev_x[a])
			var rel_vy: float = (pos_y[b] - prev_y[b]) - (pos_y[a] - prev_y[a])
			var along: float = (rel_vx * nx + rel_vy * ny) * 0.12 * 0.5
			pos_x[a] += nx * along
			pos_y[a] += ny * along
			pos_x[b] -= nx * along
			pos_y[b] -= ny * along
	cells.set("cell_pos_x", pos_x)
	cells.set("cell_pos_y", pos_y)
	cells.set("cell_orientation", orientations)
	if use_velocity:
		cells.set("cell_vel_x", vel_x)
		cells.set("cell_vel_y", vel_y)
	# 倒序删除，避免每次 remove_at 后索引位移。
	for i in range(broken.size() - 1, -1, -1):
		cells.call("remove_link", broken[i])
