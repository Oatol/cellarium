#pragma once

#include "godot_cpp/classes/ref_counted.hpp"
#include "godot_cpp/variant/dictionary.hpp"
#include "godot_cpp/variant/packed_float32_array.hpp"
#include "godot_cpp/variant/packed_float64_array.hpp"
#include "godot_cpp/variant/packed_int32_array.hpp"
#include "godot_cpp/variant/packed_byte_array.hpp"
#include "godot_cpp/variant/vector2.hpp"

using namespace godot;

class CellSpatial : public RefCounted {
	GDCLASS(CellSpatial, RefCounted)

protected:
	static void _bind_methods();

public:
	CellSpatial() = default;
	~CellSpatial() override = default;

	// v0.79.0：NaN 源头追踪。`step_verlet_and_links` 里检测到第一次「写入非有限位置」时
	// 记下 stage（1=积分 2=连接约束）与当时的 x/y/vx/correction，供 GDScript 诊断读取。
	Dictionary get_nan_trace() const;
	void reset_nan_trace();

	Dictionary build_neighbor_csr(const PackedFloat64Array &pos_x,
			const PackedFloat64Array &pos_y, const PackedByteArray &alive,
			double cell_size);

	PackedFloat32Array collect_inputs_batch(const PackedFloat32Array &energies,
			const PackedByteArray &alive, const PackedByteArray &types,
			const PackedFloat32Array &fields_flat, const PackedInt32Array &sample_indices,
			const PackedInt32Array &neighbor_offsets, const PackedInt32Array &neighbor_values,
			double energy_max);

	// v0.36.0: fused path — builds the grid once and counts same/other neighbors inline,
	// avoiding the per-tick CSR materialization that dominated behavior. Produces the
	// exact same 8-channel inputs as collect_inputs_batch; bit-identical by construction
	// since only integer neighbor counts are involved and no sort is required.
	// v0.60.0: field_baseline / field_scale 把 5 个场通道归一化到网络的 -1..1 输入域。
	// 场值是物理量（营养浓度、开尔文温度），直接 clamp 会把 273 K 钳成 1.0、把营养钳成常数，
	// 8 个输入里 5 个因此恒为常数。传空数组时退回旧行为（baseline=0, scale=1）。
	PackedFloat32Array collect_inputs_grid(const PackedFloat64Array &pos_x,
			const PackedFloat64Array &pos_y, const PackedFloat32Array &energies,
			const PackedByteArray &alive, const PackedByteArray &types,
			const PackedFloat32Array &fields_flat, const PackedInt32Array &sample_indices,
			double cell_size, double energy_max,
			const PackedFloat32Array &field_baseline = PackedFloat32Array(),
			const PackedFloat32Array &field_scale = PackedFloat32Array());

	// alive added so dead cells are excluded exactly as in GDScript build_collision_pairs_flat.
	Dictionary resolve_collisions(const PackedFloat64Array &pos_x,
			const PackedFloat64Array &pos_y, const PackedByteArray &alive,
			const PackedFloat32Array &radius_scales,
			const PackedFloat32Array &stiffnesses, double cell_radius,
			double cell_size, int iterations);

	// v0.47.0: Cell Lab 式单轮软弹力碰撞。单次网格遍历、不迭代、不物化 pairs，
	// 每对只推开穿透深度的一部分，剩余穿透由后续 tick 松弛。旧 resolve_collisions
	// 保留用于 A/B 与回放兼容。
	// cell_size <= 0 → 内核按「2 × cell_radius × 存活细胞最大半径倍率」自动推导，
	// 保证 9 格邻域不漏对（推导公式与 GDScript 回退路径逐位同序）。
	// v0.55.0: link_a/link_b 标识**已连接**细胞对。
	// v0.61.0: 已连接对不再整体豁免接触 —— 目标距离改取「连接静息距」
	// （r_a + r_b − 2·gap·min + 2·len·min，等半径时 1.5r），与连接弹簧同目标，
	// 两者不再互相顶。原 `if (linked.has(a,b)) return;` 让连接对完全跳过接触，
	// 10% 的连接被压到静息距 53%，共享弦切到 0.20r 附近（`RATIO p10=0.401`）。
	// link_gap_ratio / link_length_ratio 必须与 `CellPhysics.LINK_GAP_RATIO` /
	// `LINK_LENGTH_RATIO` 逐字面量相等，否则 parity 分叉。
	Dictionary resolve_collisions_soft(const PackedFloat64Array &pos_x,
			const PackedFloat64Array &pos_y, const PackedByteArray &alive,
			const PackedFloat32Array &radius_scales,
			const PackedFloat32Array &stiffnesses, double cell_radius,
			double cell_size, double softness,
			const PackedInt32Array &link_a, const PackedInt32Array &link_b,
			double link_gap_ratio = 0.4, double link_length_ratio = 0.15);

	// v0.62.0: 力模型接触。返回 count*2 的交错冲量（fx, fy），单位是「每 tick 的速度增量」。
	// 形式照抄 Cell Lab `CellWorld` 的 `d50`（纯代数、无超越函数）：
	//   d50 = (-s+r1-r2)(-s-r1+r2)(-s+r1+r2)(s+r1+r2) / s²
	// 在相切 s = r1+r2 处恰好为 0，因此与连接弹簧/位置约束天然共存，不需要「跳过连接对」。
	// **已连接对同样施加接触力**，但两侧半径各缩 `gap_ratio − length_ratio`
	// （= 0.25r），使力在「连接静息距」而非相切距归零 —— 与位置约束同目标，
	// 这样位置投影被移除后连接对不会被压扁（v0.61.0 的效果得以保留）。
	// 刚度按调和平均分配（Cell Lab 同式），质量 ∝ scale²。
	// v0.64.0: 返回 count*3 交错（fx, fy, spin_impulse）。第三分量是角速度增量：
	// 接触点的切向相对速度按「滚动无滑」目标 `spin_target = -v_tan / r` 松弛，
	// 于是被推着走的细胞会滚起来。prev_x/prev_y/spin 传空数组时 spin_impulse 恒为 0，
	// 退回 v0.63 的纯平移行为。
	PackedFloat32Array accumulate_contact_forces(const PackedFloat64Array &pos_x,
			const PackedFloat64Array &pos_y, const PackedByteArray &alive,
			const PackedFloat32Array &radius_scales,
			const PackedFloat32Array &stiffnesses, double cell_radius, double cell_size,
			const PackedInt32Array &link_a, const PackedInt32Array &link_b,
			double contact_stiffness, double dt,
			double link_gap_ratio = 0.4, double link_length_ratio = 0.15,
			const PackedFloat64Array &prev_x = PackedFloat64Array(),
			const PackedFloat64Array &prev_y = PackedFloat64Array(),
			const PackedFloat64Array &spin = PackedFloat64Array(),
			double spin_coupling = 0.15);

	// v0.34.0: exact port of CellPhysics.step() Verlet integration plus
	// _solve_links() constraint iterations. Side-effect-free; returns new arrays.
	// v0.52.1: 连接求解从刚性 PBD 投影改为软弹簧（Cell Lab `CellWorld` 连接力模型的
	// 位置空间等价形式）：每轮只消除 stiffness×硬化×连接数分摊 比例的误差，
	// 再对端点相对速度加阻尼。参数与 CellPhysics 的同名常量一一对应。
	// v0.55.0: Cell Lab 端点模型。连接约束的是「两侧端点重合」而不是中心距：
	//   endpoint = center + (r - gap*min(r_a,r_b) + offset) 沿 (orientation + local angle)
	// 局部角建连时写死（AdhesinLink.c/.d），所以细胞转动会带动端点 —— 连接因此约束朝向。
	Dictionary step_verlet_and_links(const PackedFloat64Array &pos_x,
			const PackedFloat64Array &pos_y, const PackedFloat64Array &prev_x,
			const PackedFloat64Array &prev_y, const PackedByteArray &alive,
			const PackedInt32Array &link_a, const PackedInt32Array &link_b,
			const PackedFloat32Array &link_offsets, const PackedByteArray &link_counts,
			const PackedFloat32Array &orientations,
			const PackedFloat32Array &local_a, const PackedFloat32Array &local_b,
			const PackedFloat32Array &radius_scales, double cell_radius,
			double gap_ratio, double damping, int constraint_iterations,
			double stiffness, double harden_gain, double harden_ratio,
			double velocity_damping, double tear_ratio, double rotation_gain,
			double rotation_max_step,
			const PackedFloat32Array &impulse_x = PackedFloat32Array(),
			const PackedFloat32Array &impulse_y = PackedFloat32Array(),
			const PackedFloat32Array &spin_impulse = PackedFloat32Array(),
			const PackedFloat64Array &spin = PackedFloat64Array(),
			double spin_damping = 0.96,
			const PackedFloat64Array &vel_x = PackedFloat64Array(),
			const PackedFloat64Array &vel_y = PackedFloat64Array());

	// v0.52.1: 每 tick 由当前半径派生连接的静止长度。Cell Lab 的静止目标不是常量，
	// 而是「两侧端点重合」：端点位于中心 + (r − gap_ratio·min(r_a,r_b)) 沿连接方向，
	// 故静止中心距 = r_a + r_b − 2·gap_ratio·min(r_a,r_b)。`link_rest_length` 由此
	// 降级为派生缓存，持久量只有 link_offsets。返回与 link_a 等长的新数组。
	PackedFloat32Array derive_link_rest_lengths(const PackedFloat32Array &radius_scales,
			const PackedInt32Array &link_a, const PackedInt32Array &link_b,
			const PackedFloat32Array &link_offsets, double cell_radius,
			double gap_ratio);

	// v0.48.0: 整场镜像查表。field_flat 是 5×R² 的扁平通道布局（通道优先，与 GPU
	// storage buffer 同序），positions 是 N×2 的扁平世界坐标。返回 N×5 扁平样本。
	// 逐位复刻 SAMPLE_SOURCE：全程 float32 运算、先减半径基准再归一化、乘法后 floor、
	// 再 clamp 到 [0, R-1]，越界位置按最近格 clamp（不做皿内判定，与 shader 一致）。
	// 用途：GPU 后端每 tick 只回读一次全场，两次按细胞采样都走本内核，省掉两次
	// submit()+sync() 停顿。
	PackedFloat32Array sample_fields_nearest(const PackedFloat32Array &field_flat,
			const PackedFloat32Array &positions, int32_t resolution,
			const Vector2 &center, double radius);
};
