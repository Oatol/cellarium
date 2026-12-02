#include "cell_spatial.h"

#include <algorithm>
#include <cmath>
#include <cstdint>
#include <limits>
#include <unordered_map>
#include <vector>

using namespace godot;

namespace {

constexpr int64_t FLAT_KEY_OFFSET = 1000000;
constexpr int64_t FLAT_KEY_SPAN = 2000001;
// v0.48.0: 环境场通道数（营养/温度/氧气/光照/信号），与 EnvironmentField.CHANNEL_COUNT 对齐。
constexpr int CHANNEL_COUNT_FOR_SAMPLING = 5;
// v0.58.0: Cell Lab 静息距公式 `r_a + r_b - 0.8*min + 2*link_l` 里的 `link_l` 比例。
// `Link.l` 建连时由 `Cell.a(5) = Gene.v[5]` 写入，钳制 [0, 0.01]，细胞基准半径 ≈0.0134
// → `link_l / r ∈ [0, 0.75]`。
// v0.59.0 取 0.15 → 静止距 = 1.5r：Cell Lab 的静止距（link_l = 0 时 1.2r）不是平衡距，
// 平衡由连接力与接触斥力（∝ 相交面积，对已连接细胞同样生效）联立决定，等半径两细胞 ≈1.5r。
// 本项目连接对跳过接触，只能把静止距直接取在平衡值上。
// **必须与 `CellPhysics.LINK_LENGTH_RATIO` 相等** —— 0.15 是二进制精确值（0.1499999…），
// 只要两边常量字面量一致、求和顺序一致，逐位 parity 就成立（`PhysicsStepParityProbe` 守着）。
constexpr double kLinkLengthRatio = 0.15;
// v0.66.0：行为网络输入维度（与 `CellNeural::INPUT_COUNT` 一致）。
// 槽 0–4 场、5 同类邻居、6 异类邻居、7 能量比、8 营养梯度、9 信号梯度。
constexpr int kBehaviorInputCount = 10;
// Guard against pathologically sparse positions making the flat grid huge.
constexpr int64_t MAX_FLAT_GRID_CELLS = 4'000'000;

inline int64_t flat_key(int64_t cx, int64_t cy) {
	return (cx + FLAT_KEY_OFFSET) * FLAT_KEY_SPAN + (cy + FLAT_KEY_OFFSET);
}

inline int64_t cell_coord(float p, double cell_size) {
	return static_cast<int64_t>(std::floor(static_cast<double>(p) / cell_size));
}

inline double clampd(double v, double lo, double hi) {
	return v < lo ? lo : (v > hi ? hi : v);
}

// CSR-style flat grid buckets, Cell Lab style: fixed array + prefix-sum offsets,
// no per-cell unordered_map hashing. Bucket contents stay in insertion order
// (cell_index ascending) so collision pair order is bit-identical to GDScript.
struct GridBuckets {
	bool use_flat = false;
	int64_t min_x = 0, min_y = 0, width = 0, height = 0;
	std::vector<int32_t> offsets;  // size cells+1
	std::vector<int32_t> data;     // cell indices grouped by bucket
	std::unordered_map<int64_t, std::vector<int32_t>> fallback;

	static GridBuckets build(const PackedFloat64Array &pos_x, const PackedFloat64Array &pos_y,
			const PackedByteArray &alive, int count, double cell_size) {
		GridBuckets g;
		std::vector<int64_t> cx(static_cast<size_t>(count));
		std::vector<int64_t> cy(static_cast<size_t>(count));
		int64_t lo_x = std::numeric_limits<int64_t>::max();
		int64_t hi_x = std::numeric_limits<int64_t>::min();
		int64_t lo_y = std::numeric_limits<int64_t>::max();
		int64_t hi_y = std::numeric_limits<int64_t>::min();
		for (int i = 0; i < count; ++i) {
			if (alive[i] == 0) {
				cx[i] = cy[i] = 0;
				continue;
			}
			cx[i] = cell_coord(pos_x[i], cell_size);
			cy[i] = cell_coord(pos_y[i], cell_size);
			lo_x = std::min(lo_x, cx[i]); hi_x = std::max(hi_x, cx[i]);
			lo_y = std::min(lo_y, cy[i]); hi_y = std::max(hi_y, cy[i]);
		}
		if (count == 0 || lo_x > hi_x) {
			g.use_flat = true;
			g.width = g.height = 0;
			g.offsets.assign(1, 0);
			return g;
		}
		// Pad by 1 on each side for 3x3 neighbor queries at the border.
		const int64_t w = hi_x - lo_x + 3;
		const int64_t h = hi_y - lo_y + 3;
		g.use_flat = (w > 0 && h > 0 && w <= MAX_FLAT_GRID_CELLS && h <= MAX_FLAT_GRID_CELLS
				&& w * h <= MAX_FLAT_GRID_CELLS);
		if (!g.use_flat) {
			for (int i = 0; i < count; ++i) {
				if (alive[i] == 0) continue;
				g.fallback[flat_key(cx[i], cy[i])].push_back(i);
			}
			return g;
		}
		g.min_x = lo_x - 1;
		g.min_y = lo_y - 1;
		g.width = w;
		g.height = h;
		const size_t cell_count = static_cast<size_t>(w * h);
		g.offsets.assign(cell_count + 1, 0);
		for (int i = 0; i < count; ++i) {
			if (alive[i] == 0) continue;
			const size_t idx = static_cast<size_t>(cx[i] - g.min_x) * static_cast<size_t>(h)
					+ static_cast<size_t>(cy[i] - g.min_y);
			g.offsets[idx + 1] = g.offsets[idx + 1] + 1;
		}
		for (size_t i = 1; i <= cell_count; ++i) {
			g.offsets[i] += g.offsets[i - 1];
		}
		g.data.resize(static_cast<size_t>(g.offsets[cell_count]));
		std::vector<int32_t> cursor(g.offsets.begin(), g.offsets.end() - 1);
		for (int i = 0; i < count; ++i) {
			if (alive[i] == 0) continue;
			const size_t idx = static_cast<size_t>(cx[i] - g.min_x) * static_cast<size_t>(h)
					+ static_cast<size_t>(cy[i] - g.min_y);
			const int32_t slot = cursor[idx];
			g.data[static_cast<size_t>(slot)] = i;
			cursor[idx] = slot + 1;
		}
		return g;
	}

	// Visit each cell in the 9-grid neighborhood; callback(cell_index) in bucket insertion order.
	template <typename Fn>
	void for_each_neighbor(int64_t cx, int64_t cy, Fn &&fn) const {
		if (use_flat) {
			for (int64_t oy = -1; oy <= 1; ++oy) {
				const int64_t gy = cy + oy - min_y;
				if (gy < 0 || gy >= height) continue;
				for (int64_t ox = -1; ox <= 1; ++ox) {
					const int64_t gx = cx + ox - min_x;
					if (gx < 0 || gx >= width) continue;
					const size_t idx = static_cast<size_t>(gx) * static_cast<size_t>(height) + static_cast<size_t>(gy);
					for (int32_t k = offsets[idx]; k < offsets[idx + 1]; ++k) {
						fn(data[static_cast<size_t>(k)]);
					}
				}
			}
		} else {
			for (int64_t oy = -1; oy <= 1; ++oy) {
				for (int64_t ox = -1; ox <= 1; ++ox) {
					const auto it = fallback.find(flat_key(cx + ox, cy + oy));
					if (it == fallback.end()) continue;
					for (const int32_t v : it->second) {
						fn(v);
					}
				}
			}
		}
	}
};

}  // namespace

Dictionary CellSpatial::build_neighbor_csr(const PackedFloat64Array &pos_x,
		const PackedFloat64Array &pos_y, const PackedByteArray &alive,
		double cell_size) {
	PackedInt32Array offsets;
	PackedInt32Array values;
	const int count = alive.size();
	offsets.resize(count + 1);
	const GridBuckets grid = GridBuckets::build(pos_x, pos_y, alive, count, cell_size);
	for (int cell_index = 0; cell_index < count; ++cell_index) {
		offsets.set(cell_index, values.size());
		if (alive[cell_index] == 0) continue;
		const int64_t cx = cell_coord(pos_x[cell_index], cell_size);
		const int64_t cy = cell_coord(pos_y[cell_index], cell_size);
		std::vector<int> found;
		grid.for_each_neighbor(cx, cy, [&](int32_t neighbor) {
			if (neighbor != cell_index) found.push_back(static_cast<int>(neighbor));
		});
		std::sort(found.begin(), found.end());
		for (const int neighbor : found) values.append(neighbor);
	}
	offsets.set(count, values.size());
	Dictionary result;
	result["offsets"] = offsets;
	result["values"] = values;
	return result;
}

PackedFloat32Array CellSpatial::collect_inputs_batch(const PackedFloat32Array &energies,
		const PackedByteArray &alive, const PackedByteArray &types,
		const PackedFloat32Array &fields_flat, const PackedInt32Array &sample_indices,
		const PackedInt32Array &neighbor_offsets, const PackedInt32Array &neighbor_values,
		double energy_max) {
	const int count = alive.size();
	PackedFloat32Array inputs;
	inputs.resize(count * kBehaviorInputCount);
	const bool use_flat = fields_flat.size() > 0 && sample_indices.size() > 0;
	const bool use_csr = neighbor_offsets.size() > count;
	const double emax = std::max(energy_max, 0.000001);
	for (int cell_index = 0; cell_index < count; ++cell_index) {
		const int out = cell_index * kBehaviorInputCount;
		for (int c = 0; c < 8; ++c) inputs.set(out + c, 0.0f);
		int sample_index = -1;
		if (use_flat && cell_index < sample_indices.size()) {
			sample_index = static_cast<int>(sample_indices[cell_index]);
		}
		if (use_flat && sample_index >= 0) {
			const int flat_offset = sample_index * 5;
			for (int channel = 0; channel < 5; ++channel) {
				if (flat_offset + channel < fields_flat.size()) {
					inputs.set(out + channel,
							static_cast<float>(clampd(static_cast<double>(fields_flat[flat_offset + channel]), -1.0, 1.0)));
				}
			}
		}
		int same_count = 0;
		int other_count = 0;
		if (use_csr) {
			const int neighbor_start = static_cast<int>(neighbor_offsets[cell_index]);
			const int neighbor_end = static_cast<int>(neighbor_offsets[cell_index + 1]);
			for (int cursor = neighbor_start; cursor < neighbor_end; ++cursor) {
				const int neighbor = static_cast<int>(neighbor_values[cursor]);
				if (neighbor < 0 || neighbor >= alive.size() || neighbor == cell_index || alive[neighbor] == 0) continue;
				if (types[neighbor] == types[cell_index]) ++same_count; else ++other_count;
			}
		}
		inputs.set(out + 5, static_cast<float>(std::min(static_cast<double>(same_count) / 8.0, 1.0)));
		inputs.set(out + 6, static_cast<float>(std::min(static_cast<double>(other_count) / 8.0, 1.0)));
		inputs.set(out + 7, static_cast<float>(clampd(static_cast<double>(energies[cell_index]) / emax, 0.0, 1.0)));
	}
	return inputs;
}

PackedFloat32Array CellSpatial::collect_inputs_grid(const PackedFloat64Array &pos_x,
		const PackedFloat64Array &pos_y, const PackedFloat32Array &energies,
		const PackedByteArray &alive, const PackedByteArray &types,
		const PackedFloat32Array &fields_flat, const PackedInt32Array &sample_indices,
		double cell_size, double energy_max,
		const PackedFloat32Array &field_baseline, const PackedFloat32Array &field_scale) {
	const int count = alive.size();
	PackedFloat32Array inputs;
	inputs.resize(count * kBehaviorInputCount);
	// v0.45：内层逐次 inputs.set() 含 COW + 边界检查（1025 细胞 ×8 次）；
	// 一次取裸指针直写，float32 舍入顺序与遍历语义完全不变，逐位等价。
	// 与 v0.44 resolve_collisions 同款改法，由 spatial_parity / NativeParityProbe 双重闸门保证。
	float *out_ptr = inputs.ptrw();
	const uint8_t *alive_ptr = alive.ptr();
	const uint8_t *types_ptr = types.ptr();
	const double *px = pos_x.ptr();
	const double *py = pos_y.ptr();
	const float *energy_ptr = energies.ptr();
	const float *fields_ptr = fields_flat.ptr();
	const int32_t *sample_ptr = sample_indices.ptr();
	const bool use_flat = fields_flat.size() > 0 && sample_indices.size() > 0;
	// v0.60.0：场通道归一化。场值是物理量（营养浓度、开尔文温度），
	// 不换算直接 clamp(-1,1) 会让 273 K 恒等于 1.0、营养恒等于常数。
	// 空数组时保持旧行为（baseline=0、scale=1），CollectInputsGridParityProbe 依赖这一点。
	const bool use_norm = field_baseline.size() >= 5 && field_scale.size() >= 5;
	const float *base_ptr = use_norm ? field_baseline.ptr() : nullptr;
	const float *scale_ptr = use_norm ? field_scale.ptr() : nullptr;
	const double emax = std::max(energy_max, 0.000001);
	const GridBuckets grid = GridBuckets::build(pos_x, pos_y, alive, count, cell_size);
	for (int cell_index = 0; cell_index < count; ++cell_index) {
		const int out = cell_index * kBehaviorInputCount;
		for (int c = 0; c < kBehaviorInputCount; ++c) out_ptr[out + c] = 0.0f;
		if (alive_ptr[cell_index] == 0) continue;
		int sample_index = -1;
		if (use_flat && cell_index < sample_indices.size()) {
			sample_index = static_cast<int>(sample_ptr[cell_index]);
		}
		if (use_flat && sample_index >= 0) {
			const int flat_offset = sample_index * 5;
			for (int channel = 0; channel < 5; ++channel) {
				if (flat_offset + channel < fields_flat.size()) {
					double value = static_cast<double>(fields_ptr[flat_offset + channel]);
					if (use_norm) {
						const double base = static_cast<double>(base_ptr[channel]);
						double scale = static_cast<double>(scale_ptr[channel]);
						if (scale < 1e-6) scale = 1e-6;
						value = (value - base) / scale;
					}
					out_ptr[out + channel] = static_cast<float>(clampd(value, -1.0, 1.0));
				}
			}
		}
		int same_count = 0;
		int other_count = 0;
		const int64_t cx = cell_coord(px[cell_index], cell_size);
		const int64_t cy = cell_coord(py[cell_index], cell_size);
		const uint8_t self_type = types_ptr[cell_index];
		grid.for_each_neighbor(cx, cy, [&](int32_t neighbor) {
			if (neighbor == cell_index || neighbor < 0 || neighbor >= count || alive_ptr[neighbor] == 0) return;
			if (types_ptr[neighbor] == self_type) ++same_count; else ++other_count;
		});
		out_ptr[out + 5] = static_cast<float>(std::min(static_cast<double>(same_count) / 8.0, 1.0));
		out_ptr[out + 6] = static_cast<float>(std::min(static_cast<double>(other_count) / 8.0, 1.0));
		out_ptr[out + 7] = static_cast<float>(clampd(static_cast<double>(energy_ptr[cell_index]) / emax, 0.0, 1.0));
	}
	return inputs;
}

Dictionary CellSpatial::resolve_collisions(const PackedFloat64Array &pos_x_in,
		const PackedFloat64Array &pos_y_in, const PackedByteArray &alive,
		const PackedFloat32Array &radius_scales,
		const PackedFloat32Array &stiffnesses, double cell_radius,
		double cell_size, int iterations) {
	// v0.80.0：位置改 float64 存储，这里同步。
	PackedFloat64Array pos_x = pos_x_in;
	PackedFloat64Array pos_y = pos_y_in;
	const int count = pos_x.size();
	// v0.45：内层 pair 循环原本每次走 PackedFloat32Array::set/operator[]（含 COW 与边界检查）。
	// 这里一次取可写裸指针，读写仍是 float32 → double → float32 的原顺序，逐位等价。
	double *px = pos_x.ptrw();
	double *py = pos_y.ptrw();
	const uint8_t *alive_ptr = alive.ptr();
	const float *scale_ptr = radius_scales.ptr();
	const float *stiff_ptr = stiffnesses.ptr();

	auto build_pairs = [&]() -> std::vector<int> {
		const GridBuckets grid = GridBuckets::build(pos_x, pos_y, alive, count, cell_size);
		std::vector<int> pairs;
		for (int a = 0; a < count; ++a) {
			if (alive_ptr[a] == 0) continue;
			const int64_t cx = cell_coord(px[a], cell_size);
			const int64_t cy = cell_coord(py[a], cell_size);
			const double ax = static_cast<double>(px[a]);
			const double ay = static_cast<double>(py[a]);
			const double scale_a = (a < radius_scales.size()) ? static_cast<double>(scale_ptr[a]) : 1.0;
			const double contact_a = cell_radius * scale_a;
			grid.for_each_neighbor(cx, cy, [&](int32_t bv) {
				const int b = static_cast<int>(bv);
				if (b <= a) return;
				if (cell_radius > 0.0) {
					const double dx = static_cast<double>(px[b]) - ax;
					const double dy = static_cast<double>(py[b]) - ay;
					const double scale_b = (b < radius_scales.size()) ? static_cast<double>(scale_ptr[b]) : 1.0;
					const double contact_distance = contact_a + cell_radius * scale_b;
					if (dx * dx + dy * dy > contact_distance * contact_distance * 4.0) return;
				}
				pairs.push_back(a);
				pairs.push_back(b);
			});
		}
		return pairs;
	};

	std::vector<int> pairs = build_pairs();
	int resolved = 0;
	for (int iteration = 0; iteration < iterations; ++iteration) {
		if (iteration > 0 && iteration % 3 == 0) pairs = build_pairs();
		int round_resolved = 0;
		double max_correction = 0.0;
		for (size_t pair_index = 0; pair_index + 1 < pairs.size(); pair_index += 2) {
			const int a = pairs[pair_index];
			const int b = pairs[pair_index + 1];
			const double dx = static_cast<double>(px[b]) - static_cast<double>(px[a]);
			const double dy = static_cast<double>(py[b]) - static_cast<double>(py[a]);
			const double scale_a = (a < radius_scales.size()) ? static_cast<double>(scale_ptr[a]) : 1.0;
			const double scale_b = (b < radius_scales.size()) ? static_cast<double>(scale_ptr[b]) : 1.0;
			const double contact_distance = cell_radius * (scale_a + scale_b);
			const double distance_squared = dx * dx + dy * dy;
			if (distance_squared > contact_distance * contact_distance + 0.000001) continue;
			const double distance = std::sqrt(distance_squared);
			if (distance >= contact_distance) continue;
			double normal_x = 1.0, normal_y = 0.0;
			if (distance > 0.000001) {
				normal_x = dx / distance;
				normal_y = dy / distance;
			}
			double stiffness = 1.0;
			if (a < stiffnesses.size() && b < stiffnesses.size()) {
				stiffness = clampd((static_cast<double>(stiff_ptr[a]) + static_cast<double>(stiff_ptr[b])) * 0.5, 0.25, 2.0);
			}
			const double correction = (contact_distance - distance) * 0.5 * stiffness;
			px[a] = static_cast<float>(static_cast<double>(px[a]) - normal_x * correction);
			py[a] = static_cast<float>(static_cast<double>(py[a]) - normal_y * correction);
			px[b] = static_cast<float>(static_cast<double>(px[b]) + normal_x * correction);
			py[b] = static_cast<float>(static_cast<double>(py[b]) + normal_y * correction);
			++round_resolved;
			max_correction = std::max(max_correction, correction);
		}
		resolved += round_resolved;
		if (max_correction < 0.001) break;
	}

	Dictionary result;
	result["pos_x"] = pos_x;
	result["pos_y"] = pos_y;
	result["resolved"] = resolved;
	return result;
}

// v0.47：Cell Lab 式单轮软弹力碰撞。
// 与 resolve_collisions 的结构性差别（性能与手感同时来自这里）：
//   1. 只遍历一次固定网格，不迭代、不在中途重建网格（旧路径 6 轮 + 2 次重建）；
//   2. 不物化 pairs 向量，直接在 9 格邻域里判定，省掉每 tick 数万次 push_back；
//   3. 先比距离平方再开方，与 Cell Lab `d46 < d49*d49` 同序；
//   4. 每对只推开穿透深度的一部分（softness），剩余穿透留到后续 tick 继续松弛，
//      不做 Gauss-Seidel 反复修正 —— 这正是 Cell Lab 的软弹力手感，也避免多轮
//      位置修正反复注入能量造成的抖动；
//   5. cell_size <= 0 时按实际最大半径自动推导：9 格邻域只覆盖 Chebyshev 距离
//      ≤ cell_size，而 |Δ|∞ ≤ |Δ|₂，所以要保证不漏对必须 cell_size ≥ 最大接触距离。
//      旧路径写死 64.0，而典型细胞直径只有 14 —— 每桶挤 ~20 个细胞、9 桶扫 180 个
//      候选却只有 ~6 个真邻居，这是碰撞成本的主因（实测 64→14 单项就有 2.5×）。
namespace {
// v0.55.0: 连接对查询用的开放寻址哈希（key = min*count+max+1，0 表示空槽）。
// 连接数远小于细胞数平方，线性探测足够；构建 O(L)、查询 O(1)。
struct LinkPairSet {
	std::vector<uint64_t> slots;
	uint64_t mask = 0;
	int cells = 1;

	void build(const PackedInt32Array &la, const PackedInt32Array &lb, int cell_count) {
		cells = cell_count > 0 ? cell_count : 1;
		const int link_count = la.size();
		if (link_count <= 0) {
			slots.clear();
			mask = 0;
			return;
		}
		size_t capacity = 8;
		while (capacity < static_cast<size_t>(link_count) * 2 + 8) capacity <<= 1;
		slots.assign(capacity, 0);
		mask = static_cast<uint64_t>(capacity - 1);
		for (int i = 0; i < link_count; ++i) {
			int a = la[i];
			int b = lb[i];
			if (a < 0 || b < 0 || a == b) continue;
			if (a > b) { const int t = a; a = b; b = t; }
			const uint64_t key = static_cast<uint64_t>(a) * static_cast<uint64_t>(cells) +
					static_cast<uint64_t>(b) + 1;
			size_t slot = static_cast<size_t>(key * 0x9E3779B97F4A7C15ull) & mask;
			while (slots[slot] != 0 && slots[slot] != key) slot = (slot + 1) & mask;
			slots[slot] = key;
		}
	}

	bool has(int a, int b) const {
		if (slots.empty()) return false;
		if (a > b) { const int t = a; a = b; b = t; }
		const uint64_t key = static_cast<uint64_t>(a) * static_cast<uint64_t>(cells) +
				static_cast<uint64_t>(b) + 1;
		size_t slot = static_cast<size_t>(key * 0x9E3779B97F4A7C15ull) & mask;
		while (slots[slot] != 0) {
			if (slots[slot] == key) return true;
			slot = (slot + 1) & mask;
		}
		return false;
	}
};

// v0.79.0：NaN 源头追踪。只在第一次命中时填充，后续不再覆盖。
struct NanTraceSlot {
	bool valid = false;
	int64_t cell = -1;
	int stage = 0;   // 1 = 积分 (x + vx)，2 = 连接约束 (pos + correction)
	double x = 0.0;
	double y = 0.0;
	double vx = 0.0;
	double vy = 0.0;
	double correction = 0.0;
	double extra = 0.0;   // stage 2 时记录 rest（静息距）
};
NanTraceSlot g_nan_trace;
} // namespace

Dictionary CellSpatial::resolve_collisions_soft(const PackedFloat64Array &pos_x_in,
		const PackedFloat64Array &pos_y_in, const PackedByteArray &alive,
		const PackedFloat32Array &radius_scales,
		const PackedFloat32Array &stiffnesses, double cell_radius,
		double cell_size, double softness,
		const PackedInt32Array &link_a, const PackedInt32Array &link_b,
		double link_gap_ratio, double link_length_ratio) {
	// v0.80.0：位置改 float64 存储，这里同步。
	PackedFloat64Array pos_x = pos_x_in;
	PackedFloat64Array pos_y = pos_y_in;
	const int count = pos_x.size();
	double *px = pos_x.ptrw();
	double *py = pos_y.ptrw();
	const uint8_t *alive_ptr = alive.ptr();
	const float *scale_ptr = radius_scales.ptr();
	const float *stiff_ptr = stiffnesses.ptr();
	const int scale_count = radius_scales.size();
	const int stiff_count = stiffnesses.size();
	const double soft = clampd(softness, 0.0, 1.0);

	double effective_cell_size = cell_size;
	if (effective_cell_size <= 0.0) {
		// 与 GDScript 回退路径完全同序：先求存活细胞的最大半径倍率，再乘 2×cell_radius。
		double max_scale = 0.0;
		for (int i = 0; i < count; ++i) {
			if (alive_ptr[i] == 0 || i >= scale_count) continue;
			const double s = static_cast<double>(scale_ptr[i]);
			if (s > max_scale) max_scale = s;
		}
		if (max_scale <= 0.0) max_scale = 1.0;
		effective_cell_size = 2.0 * cell_radius * max_scale;
		if (effective_cell_size < 1.0) effective_cell_size = 1.0;
	}

	LinkPairSet linked;
	linked.build(link_a, link_b, count);
	const GridBuckets grid = GridBuckets::build(pos_x, pos_y, alive, count, effective_cell_size);
	int resolved = 0;
	double max_penetration = 0.0;
	for (int a = 0; a < count; ++a) {
		if (alive_ptr[a] == 0) continue;
		const int64_t cx = cell_coord(px[a], effective_cell_size);
		const int64_t cy = cell_coord(py[a], effective_cell_size);
		const double scale_a = (a < scale_count) ? static_cast<double>(scale_ptr[a]) : 1.0;
		grid.for_each_neighbor(cx, cy, [&](int32_t bv) {
			const int b = static_cast<int>(bv);
			if (b <= a) return;
			const double scale_b = (b < scale_count) ? static_cast<double>(scale_ptr[b]) : 1.0;
			const double radius_a = cell_radius * scale_a;
			const double radius_b = cell_radius * scale_b;
			// v0.61.0：已连接对不再整体豁免接触。Cell Lab 的接触是**力**（∝ 相交面积，
			// 2r 处平滑归零），与连接弹簧可以共存；我们的接触是**位置投影**，与弹簧同时作用
			// 会互相顶。解法不是跳过，而是把已连接对的目标距离取在「连接静息距」——
			// 与弹簧同目标（等半径 1.5r），两者不再对抗。
			// 原实现 `if (linked.has(a, b)) return;` 让连接对完全跳过接触，实测 10% 的连接
			// 被压到静息距 53%（`RATIO p10=0.401`），共享弦切到 0.20r 附近 = 「切得太深」。
			const bool is_linked = linked.has(a, b);
			const double min_radius = std::min(radius_a, radius_b);
			const double contact = is_linked
					? (radius_a + radius_b - 2.0 * link_gap_ratio * min_radius
							+ 2.0 * link_length_ratio * min_radius)
					: (radius_a + radius_b);
			const double dx = static_cast<double>(px[b]) - static_cast<double>(px[a]);
			const double dy = static_cast<double>(py[b]) - static_cast<double>(py[a]);
			const double distance_squared = dx * dx + dy * dy;
			if (distance_squared >= contact * contact) return;
			const double distance = std::sqrt(distance_squared);
			double normal_x = 1.0;
			double normal_y = 0.0;
			if (distance > 0.000001) {
				normal_x = dx / distance;
				normal_y = dy / distance;
			}
			double stiffness = 1.0;
			if (a < stiff_count && b < stiff_count) {
				stiffness = clampd((static_cast<double>(stiff_ptr[a]) + static_cast<double>(stiff_ptr[b])) * 0.5, 0.25, 2.0);
			}
			const double penetration = contact - distance;
			const double correction = penetration * 0.5 * stiffness * soft;
			px[a] = static_cast<float>(static_cast<double>(px[a]) - normal_x * correction);
			py[a] = static_cast<float>(static_cast<double>(py[a]) - normal_y * correction);
			px[b] = static_cast<float>(static_cast<double>(px[b]) + normal_x * correction);
			py[b] = static_cast<float>(static_cast<double>(py[b]) + normal_y * correction);
			++resolved;
			max_penetration = std::max(max_penetration, penetration);
		});
	}

	Dictionary result;
	result["pos_x"] = pos_x;
	result["pos_y"] = pos_y;
	result["resolved"] = resolved;
	result["max_penetration"] = max_penetration;
	result["cell_size"] = effective_cell_size;
	return result;
}

PackedFloat32Array CellSpatial::accumulate_contact_forces(const PackedFloat64Array &pos_x,
		const PackedFloat64Array &pos_y, const PackedByteArray &alive,
		const PackedFloat32Array &radius_scales,
		const PackedFloat32Array &stiffnesses, double cell_radius, double cell_size,
		const PackedInt32Array &link_a, const PackedInt32Array &link_b,
		double contact_stiffness, double dt,
		double link_gap_ratio, double link_length_ratio,
		const PackedFloat64Array &prev_x, const PackedFloat64Array &prev_y,
		const PackedFloat64Array &spin, double spin_coupling) {
	const int count = alive.size();
	PackedFloat32Array forces;
	forces.resize(count * 3);
	forces.fill(0.0f);
	if (count <= 0) return forces;
	const double *px = pos_x.ptr();
	const double *py = pos_y.ptr();
	const uint8_t *alive_ptr = alive.ptr();
	const float *scale_ptr = radius_scales.ptr();
	const float *stiff_ptr = stiffnesses.ptr();
	const int scale_count = radius_scales.size();
	const int stiff_count = stiffnesses.size();
	double effective_cell_size = cell_size;
	if (effective_cell_size <= 0.0) {
		double max_scale = 0.0;
		for (int i = 0; i < count; ++i) {
			if (alive_ptr[i] == 0 || i >= scale_count) continue;
			const double s = static_cast<double>(scale_ptr[i]);
			if (s > max_scale) max_scale = s;
		}
		if (max_scale <= 0.0) max_scale = 1.0;
		effective_cell_size = 2.0 * cell_radius * max_scale;
		if (effective_cell_size < 1.0) effective_cell_size = 1.0;
	}
	LinkPairSet linked;
	linked.build(link_a, link_b, count);
	const GridBuckets grid = GridBuckets::build(pos_x, pos_y, alive, count, effective_cell_size);
	float *out = forces.ptrw();
	// v0.62.0：用 double 累加、最后一次转 float32。逐元素 `float += float` 与 GDScript 的
	// `double - double → float32` 舍入不同，会让 NativeParityProbe 在第一个 tick 就分叉。
	// 第三分量是角速度增量（滚动无滑松弛），前两分量仍是平移冲量。
	const bool use_spin = prev_x.size() >= count && prev_y.size() >= count
			&& spin.size() >= count;
	const double *prev_x_ptr = use_spin ? prev_x.ptr() : nullptr;
	const double *prev_y_ptr = use_spin ? prev_y.ptr() : nullptr;
	const double *spin_ptr = use_spin ? spin.ptr() : nullptr;
	const double spin_gain = spin_coupling > 0.0 ? spin_coupling : 0.15;
	std::vector<double> acc(static_cast<size_t>(count) * 3, 0.0);
	const double k_contact = contact_stiffness > 0.0 ? contact_stiffness : 1.0;
	const double step_dt = dt > 0.0 ? dt : (1.0 / 60.0);
	for (int a = 0; a < count; ++a) {
		if (alive_ptr[a] == 0) continue;
		const int64_t cx = cell_coord(px[a], effective_cell_size);
		const int64_t cy = cell_coord(py[a], effective_cell_size);
		const double scale_a = (a < scale_count) ? static_cast<double>(scale_ptr[a]) : 1.0;
		const double mass_a = scale_a * scale_a;
		// v0.78.0：自身位置非有限时直接跳过，否则会给所有邻居注入 NaN。
		if (!std::isfinite(static_cast<double>(px[a])) || !std::isfinite(static_cast<double>(py[a]))) continue;
		grid.for_each_neighbor(cx, cy, [&](int32_t bv) {
			const int b = static_cast<int>(bv);
			if (b <= a) return;
			const double scale_b = (b < scale_count) ? static_cast<double>(scale_ptr[b]) : 1.0;
			double r1 = cell_radius * scale_a;
			double r2 = cell_radius * scale_b;
			// 已连接对：两侧半径各缩 (gap − length)，力在「连接静息距」归零而不是相切距。
			// 这样位置投影被移除后连接对不会被压扁（v0.61.0 的 p10 效果得以保留）。
			if (linked.has(a, b)) {
				const double shrink = (link_gap_ratio - link_length_ratio) * 0.5;
				const double min_radius = r1 < r2 ? r1 : r2;
				const double delta = shrink * min_radius;
				r1 -= delta;
				r2 -= delta;
				if (r1 < 1e-6 || r2 < 1e-6) return;
			}
			const double dx = static_cast<double>(px[b]) - static_cast<double>(px[a]);
			const double dy = static_cast<double>(py[b]) - static_cast<double>(py[a]);
			const double s2 = dx * dx + dy * dy;
			// v0.78.0：必须先挡 NaN。NaN 参与的比较恒为 false，所以下面两个判据
			// （`s2 >= sum²`、`s2 <= 1e-12`）对 NaN 全都不成立 —— 代码会继续往下算，
			// 生成 NaN 力并**传染给邻居**（一个 NaN 细胞能污染 8 个），复位数因此成片出现。
			if (!std::isfinite(s2)) return;
			const double sum_radius = r1 + r2;
			if (s2 >= sum_radius * sum_radius || s2 <= 1e-12) return;
			const double s = std::sqrt(s2);
			// v0.80.0：把 Heron 式钳进有效域。d50 = 弦长²，只在 |r1−r2| ≤ s ≤ r1+r2 有定义；
			// 一圆完全含于另一圆时（s < |r1−r2|）四个因子里有两个反号、弦长不存在，
			// 直接算会得到负的 d50 甚至 -inf。钳到下界后 d50 = 0（无弦 = 无接触面）。
			const double diff_radius = std::fabs(r1 - r2);
			const double s_valid = s < diff_radius ? diff_radius : s;
			// Cell Lab `CellWorld` 的 d50：纯代数、无超越函数；s = r1+r2 处恰为 0。
			const double d50 = ((-s_valid + r1 - r2) * (-s_valid - r1 + r2) *
					(-s_valid + r1 + r2) * (s_valid + r1 + r2)) / (s_valid * s_valid);
			double k1 = 1.0;
			double k2 = 1.0;
			if (a < stiff_count) k1 = clampd(static_cast<double>(stiff_ptr[a]), 0.25, 2.0);
			if (b < stiff_count) k2 = clampd(static_cast<double>(stiff_ptr[b]), 0.25, 2.0);
			// 力 → 每 tick 的速度增量（除以质量），调用方直接加进速度。
			// v0.80.0：分母从 `s` 改为 `max(s, 0.05·(r1+r2))`。原式 `/s` 在 s→0 时按 1/s 发散
			// （无上限），是 NaN 的来源之一。
			// 钳制点取 **5% 相切距**（= 0.1r）而不是半个相切距：分裂出生距是 0.2r，
			// 仍在钳制线之上，**分裂弹开的推力与旧版逐位一致**；只有近乎完全重合的
			// 病态重叠才封顶。上界 = 4·min²/(0.05·sum)/60 ≈ 0.67r / tick。
			const double kDenomFloorRatio = 0.05;
			const double s_denom = s_valid > sum_radius * kDenomFloorRatio
					? s_valid : sum_radius * kDenomFloorRatio;
			const double raw_magnitude = (d50 * k_contact) / ((0.5 / k1) + (0.5 / k2)) / s_denom * step_dt;
			const double impulse_cap = cell_radius * 2.0 > 0.0 ? cell_radius * 2.0 : 1.0;
			const double magnitude = raw_magnitude < impulse_cap ? raw_magnitude : impulse_cap;
			const double nx = dx / s;
			const double ny = dy / s;
			const double mass_b = scale_b * scale_b;
			// 方向：a 沿 -(b−a) 被推、b 沿 +(b−a) 被推，即**互相远离**。
			// （Cell Lab `cell.g += (x_self − x_other) * dA`，dA 在相交时为正。）
			acc[static_cast<size_t>(a) * 3 + 0] -= nx * magnitude / mass_a;
			acc[static_cast<size_t>(a) * 3 + 1] -= ny * magnitude / mass_a;
			acc[static_cast<size_t>(b) * 3 + 0] += nx * magnitude / mass_b;
			acc[static_cast<size_t>(b) * 3 + 1] += ny * magnitude / mass_b;
			if (use_spin) {
				// 接触点的切向相对速度（法向 n 的垂直方向）。滚动无滑时角速度应为
				// `-v_tan / r`；这里只做松弛，避免接触瞬间角速度跳变。
				const double rvx = (static_cast<double>(px[b]) - static_cast<double>(prev_x_ptr[b]))
						- (static_cast<double>(px[a]) - static_cast<double>(prev_x_ptr[a]));
				const double rvy = (static_cast<double>(py[b]) - static_cast<double>(prev_y_ptr[b]))
						- (static_cast<double>(py[a]) - static_cast<double>(prev_y_ptr[a]));
				const double v_tan = rvx * (-ny) + rvy * nx;
				// 滚动无滑：接触点切向速度相等。n 从 a 指向 b、t = (-ny, nx)，
				// a 的接触点在 +n 侧、b 在 -n 侧，故 `spin_a = +v_tan/r_a`、`spin_b = −v_tan/r_b`。
				const double target_a = (r1 > 1e-6) ? v_tan / r1 : 0.0;
				const double target_b = (r2 > 1e-6) ? -v_tan / r2 : 0.0;
				acc[static_cast<size_t>(a) * 3 + 2] +=
						(target_a - static_cast<double>(spin_ptr[a])) * spin_gain;
				acc[static_cast<size_t>(b) * 3 + 2] +=
						(target_b - static_cast<double>(spin_ptr[b])) * spin_gain;
			}
		});
	}
	for (int i = 0; i < count * 3; ++i) {
		out[i] = static_cast<float>(acc[static_cast<size_t>(i)]);
	}
	return forces;
}

Dictionary CellSpatial::step_verlet_and_links(const PackedFloat64Array &pos_x,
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
		const PackedFloat32Array &impulse_x, const PackedFloat32Array &impulse_y,
		const PackedFloat32Array &spin_impulse, const PackedFloat64Array &spin,
		double spin_damping,
		const PackedFloat64Array &vel_x, const PackedFloat64Array &vel_y) {
	PackedFloat64Array next_pos_x = pos_x;
	PackedFloat64Array next_pos_y = pos_y;
	PackedFloat64Array next_prev_x = prev_x;
	PackedFloat64Array next_prev_y = prev_y;
	PackedFloat32Array next_orientation = orientations;
	PackedFloat64Array next_spin = spin;
	PackedFloat64Array next_vel_x = vel_x;
	PackedFloat64Array next_vel_y = vel_y;
	const int count = alive.size();
	// v0.62.0：接触力模型的冲量入口。数组为空时完全退回旧的「无外力」积分，
	// 旧的 state hash 与 `PhysicsStepParityProbe` 的语义都不变。
	const bool use_impulse = impulse_x.size() >= count && impulse_y.size() >= count;
	const float *impulse_x_ptr = use_impulse ? impulse_x.ptr() : nullptr;
	const float *impulse_y_ptr = use_impulse ? impulse_y.ptr() : nullptr;
	// v0.64.0：显式速度模型。`vel_x/vel_y` 非空时走「速度积分」——
	// 速度由行为步写、物理步只做 `vel += impulse; vel *= damping; pos += vel`。
	// 空数组退回旧的 Verlet 式 `v = pos − prev`（`PhysicsStepParityProbe` 依赖）。
	const bool use_velocity = vel_x.size() >= count && vel_y.size() >= count;
	const double *vel_x_ptr = use_velocity ? vel_x.ptr() : nullptr;
	const double *vel_y_ptr = use_velocity ? vel_y.ptr() : nullptr;
	for (int i = 0; i < count; ++i) {
		if (alive[i] == 0) continue;
		const double x = static_cast<double>(next_pos_x[i]);
		const double y = static_cast<double>(next_pos_y[i]);
		double vx;
		double vy;
		if (use_velocity) {
			vx = static_cast<double>(vel_x_ptr[i]);
			vy = static_cast<double>(vel_y_ptr[i]);
		} else {
			vx = x - static_cast<double>(next_prev_x[i]);
			vy = y - static_cast<double>(next_prev_y[i]);
		}
		if (use_impulse) {
			// 冲量已是「每 tick 的速度增量」（调用方已除以质量），这里只做加法。
			vx += static_cast<double>(impulse_x_ptr[i]);
			vy += static_cast<double>(impulse_y_ptr[i]);
		}
		vx *= damping;
		vy *= damping;
		// v0.68.0：单 tick 位移上限 = 一个细胞半径。深重叠时 `d50/s` 发散会把速度推到
		// 几十个半径/tick，位置溢出成 inf，随后被皿壁投影钳到中心（「吸住邻居」的 bug）。
		{
			// v0.70.0：先挡 NaN/inf 再钳制。`inf * 0 = NaN` —— 直接对溢出速度做 `vx *= shrink`
			// （shrink = max/inf = 0）会把速度变成 NaN，位置随后也是 NaN，
			// 皿壁投影只能把细胞复位到中心，于是「卡在正中心」。
			if (!std::isfinite(vx) || !std::isfinite(vy)) {
				vx = 0.0;
				vy = 0.0;
			}
			const double max_step = cell_radius > 0.0 ? cell_radius : 1.0;
			const double speed_squared = vx * vx + vy * vy;
			if (speed_squared > max_step * max_step) {
				const double shrink = max_step / std::sqrt(speed_squared);
				vx *= shrink;
				vy *= shrink;
			}
		}
		next_prev_x.set(i, x);
		next_prev_y.set(i, y);
		const double final_x = x + vx;
		const double final_y = y + vy;
		if (!g_nan_trace.valid && (!std::isfinite(final_x) || !std::isfinite(final_y))) {
			g_nan_trace.valid = true;
			g_nan_trace.cell = i;
			g_nan_trace.stage = 1;
			g_nan_trace.x = x;
			g_nan_trace.y = y;
			g_nan_trace.vx = vx;
			g_nan_trace.vy = vy;
		}
		next_pos_x.set(i, final_x);
		next_pos_y.set(i, final_y);
		if (use_velocity) {
			next_vel_x.set(i, vx);
			next_vel_y.set(i, vy);
		}
	}
	// v0.64.0：角速度积分。只有未连接细胞（link_count == 0）把 spin 写进朝向 ——
	// 已连接细胞的朝向由连接端点几何约束（`link_local_a/b` 是相对朝向的），
	// 再叠一个独立旋转会与连接求解器打架（用户 2026-11-30 决策）。
	const bool use_spin = spin_impulse.size() >= count && spin.size() >= count;
	if (use_spin) {
		const double two_pi_local = 6.28318530717958647692;
		const double damping_spin = clampd(spin_damping, 0.0, 1.0);
		for (int i = 0; i < count; ++i) {
			if (alive[i] == 0) continue;
			double angular = static_cast<double>(spin[i]) + static_cast<double>(spin_impulse[i]);
			// v0.81.0：角速度也必须挡住非有限值 —— 它会被写进 `cell_orientation`，
			// 而朝向进入 `arm_a/arm_b` 的 cos/sin，NaN 会污染连接几何与渲染旋转。
			if (!std::isfinite(angular)) angular = 0.0;
			angular *= damping_spin;
			next_spin.set(i, angular);
			const bool free_cell = (i < link_counts.size()) ? (link_counts[i] == 0) : true;
			if (free_cell) {
				const double angle = static_cast<double>(next_orientation[i]) + angular;
				double wrapped = std::fmod(angle, two_pi_local);
				if (wrapped < 0.0) wrapped += two_pi_local;
				next_orientation.set(i, static_cast<float>(wrapped));
			}
		}
	}
	const int link_total = link_a.size();
	const int link_count_size = link_counts.size();
	const int scale_count = radius_scales.size();
	const int offset_count = link_offsets.size();
	const int local_count = local_a.size() < local_b.size() ? local_a.size() : local_b.size();
	const double base_radius = cell_radius > 0.000001 ? cell_radius : 0.000001;
	const double two_pi = 6.28318530717958647692;

	// 逐连接的端点几何。写成一个 lambda，保证「位置迭代」与「撕裂判定」用完全相同的算式。
	auto radius_of = [&](int cell) {
		const double scale = (cell >= 0 && cell < scale_count)
				? static_cast<double>(radius_scales[cell]) : 1.0;
		return base_radius * scale;
	};

	for (int iteration = 0; iteration < constraint_iterations; ++iteration) {
		for (int link_index = 0; link_index < link_total; ++link_index) {
			const int a = link_a[link_index];
			const int b = link_b[link_index];
			if (a < 0 || b < 0 || a >= count || b >= count ||
					alive[a] == 0 || alive[b] == 0) {
				continue;
			}
			if (link_index >= local_count) continue;
			const double radius_a = radius_of(a);
			const double radius_b = radius_of(b);
			const double min_radius = radius_a < radius_b ? radius_a : radius_b;
			const double gap = gap_ratio * min_radius;
			const double link_length = kLinkLengthRatio * min_radius;
			const double offset = (link_index < offset_count)
					? static_cast<double>(link_offsets[link_index]) : 0.0;
			double arm_a = radius_a - gap + link_length + offset;
			double arm_b = radius_b - gap + link_length + offset;
			if (arm_a < 0.0) arm_a = 0.0;
			if (arm_b < 0.0) arm_b = 0.0;
			// 旋转约束（Cell Lab `d41 = cross(arm_a, arm_b)` 的角弹簧）：两臂必须**反平行**，
			// 即 `dir_b == dir_a + π`。与端点是否重合无关 —— 折叠时两臂端点恰好重合，
			// 按「指向对方端点」求误差会退化成无定义，折叠态因此没有恢复力。
			{
				const int rot_count_a = (a < link_count_size) ? static_cast<int>(link_counts[a]) : 1;
				const int rot_count_b = (b < link_count_size) ? static_cast<int>(link_counts[b]) : 1;
				const int rot_max = (rot_count_a > rot_count_b ? rot_count_a : rot_count_b) > 1
						? (rot_count_a > rot_count_b ? rot_count_a : rot_count_b) : 1;
				const double gain = rotation_gain / static_cast<double>(rot_max);
				double err = (((static_cast<double>(next_orientation[b]) +
						static_cast<double>(local_b[link_index])) -
						static_cast<double>(next_orientation[a])) -
						static_cast<double>(local_a[link_index])) - 3.14159265358979323846;
				err = err - two_pi * std::floor((err + 3.14159265358979323846) / two_pi);
				double step = err * 0.5 * gain;
				if (step > rotation_max_step) step = rotation_max_step;
				if (step < -rotation_max_step) step = -rotation_max_step;
				double rot_a = static_cast<double>(next_orientation[a]) + step;
				double rot_b = static_cast<double>(next_orientation[b]) - step;
				rot_a = rot_a - two_pi * std::floor(rot_a / two_pi);
				rot_b = rot_b - two_pi * std::floor(rot_b / two_pi);
				next_orientation.set(a, static_cast<float>(rot_a));
				next_orientation.set(b, static_cast<float>(rot_b));
			}
			// v0.59.0：位置约束改成**中心距**（v0.55–v0.58 约束端点距）。端点距约束有退化分支：
			// 两臂朝外时「端点距 = arm_a + arm_b」与「两细胞中心重合」同时成立 —— 弹簧认为已到
			// 静止距，细胞却叠在同一个点上。中心距约束只有唯一解。朝向仍由上面的反平行约束负责。
			const double dx = static_cast<double>(next_pos_x[b]) - static_cast<double>(next_pos_x[a]);
			const double dy = static_cast<double>(next_pos_y[b]) - static_cast<double>(next_pos_y[a]);
			const double distance = std::sqrt(dx * dx + dy * dy);
			// v0.81.0：连接求解器原先没有任何非有限保护。`distance` 一旦溢出成 inf，
			// `inverse = 1/inf = 0`、`nx = dx * 0`，而 `correction = inf * k * 0.5 = inf`，
			// 于是 `pos + nx*correction = 0 * inf = NaN` —— 一个异常坐标会顺着连接
			// 把 NaN 灌给所有相连细胞（实测一 tick 18 个同时复位）。这里直接跳过该对。
			if (!std::isfinite(distance)) {
				if (!g_nan_trace.valid) {
					g_nan_trace.valid = true;
					g_nan_trace.cell = a;
					g_nan_trace.stage = 3;
					g_nan_trace.x = static_cast<double>(next_pos_x[a]);
					g_nan_trace.y = static_cast<double>(next_pos_y[a]);
					g_nan_trace.extra = distance;
				}
				continue;
			}
			if (distance <= 0.000001) continue;
			const double rest = (arm_a + arm_b) > 0.000001 ? (arm_a + arm_b) : 0.000001;
			const double error = distance - rest;
			// 非线性硬化：偏离越大越硬（Cell Lab d35 = 1 + 2Δ²/0.0036，Δ 就是 |中心距 − 静止距|）。
			const double feature = harden_ratio * rest;
			const double hard = 1.0 + harden_gain * (error * error) / (feature * feature);
			// 连接数分摊：一个细胞连得越多，单条连接越软（Cell Lab d32 除以 max(linkCount)）。
			const int count_a = (a < link_count_size) ? static_cast<int>(link_counts[a]) : 1;
			const int count_b = (b < link_count_size) ? static_cast<int>(link_counts[b]) : 1;
			const int max_count = (count_a > count_b ? count_a : count_b) > 1
					? (count_a > count_b ? count_a : count_b) : 1;
			double k = stiffness * hard / static_cast<double>(max_count);
			if (k > 0.9) k = 0.9;
			const double inverse = 1.0 / distance;
			const double nx = dx * inverse;
			const double ny = dy * inverse;
			const double correction = error * k * 0.5;
			// v0.81.0：修正量本身非有限时跳过（`k` 来自 `hard`，`hard` 含 error²，
			// error 极大时可能溢出）。宁可这一 tick 不约束，也绝不写非有限位置。
			if (!std::isfinite(correction)) continue;
			const double new_ax = static_cast<double>(next_pos_x[a]) + nx * correction;
			const double new_ay = static_cast<double>(next_pos_y[a]) + ny * correction;
			const double new_bx = static_cast<double>(next_pos_x[b]) - nx * correction;
			const double new_by = static_cast<double>(next_pos_y[b]) - ny * correction;
			// v0.81.0：**整对一起校验**。原来只检查 a 侧，b 侧（`pos_b - n·corr`）
			// 完全没保护 —— 而 NaN 一旦落到 b 上，下一 tick 就会从积分处被记为 stage 1，
			// 看起来像「源头在积分」。要么两边都写，要么都不写。
			if (!std::isfinite(new_ax) || !std::isfinite(new_ay)
					|| !std::isfinite(new_bx) || !std::isfinite(new_by)) {
				if (!g_nan_trace.valid) {
					g_nan_trace.valid = true;
					g_nan_trace.cell = a;
					g_nan_trace.stage = 3;   // 3 = 连接约束会写出非有限位置（已跳过）
					g_nan_trace.x = static_cast<double>(next_pos_x[a]);
					g_nan_trace.y = static_cast<double>(next_pos_y[a]);
					g_nan_trace.correction = correction;
					g_nan_trace.extra = rest;
				}
				continue;
			}
			next_pos_x.set(a, new_ax);
			next_pos_y.set(a, new_ay);
			next_pos_x.set(b, new_bx);
			next_pos_y.set(b, new_by);
		}
	}
	// 端点相对速度阻尼 + 过拉伸撕裂。v0.59.0：撕裂判据与位置约束一致，都用**中心距**。
	PackedInt32Array break_links;
	for (int link_index = 0; link_index < link_total; ++link_index) {
		const int a = link_a[link_index];
		const int b = link_b[link_index];
		if (a < 0 || b < 0 || a >= count || b >= count ||
				alive[a] == 0 || alive[b] == 0) {
			continue;
		}
		if (link_index >= local_count) continue;
		const double radius_a = radius_of(a);
		const double radius_b = radius_of(b);
		const double min_radius = radius_a < radius_b ? radius_a : radius_b;
		const double gap = gap_ratio * min_radius;
		const double link_length = kLinkLengthRatio * min_radius;
		const double offset = (link_index < offset_count)
				? static_cast<double>(link_offsets[link_index]) : 0.0;
		double arm_a = radius_a - gap + link_length + offset;
		double arm_b = radius_b - gap + link_length + offset;
		if (arm_a < 0.0) arm_a = 0.0;
		if (arm_b < 0.0) arm_b = 0.0;
		const double dx = static_cast<double>(next_pos_x[b]) - static_cast<double>(next_pos_x[a]);
		const double dy = static_cast<double>(next_pos_y[b]) - static_cast<double>(next_pos_y[a]);
		const double distance = std::sqrt(dx * dx + dy * dy);
		const double rest = arm_a + arm_b;
		if (tear_ratio > 0.0 && rest > 0.000001 && distance > tear_ratio * rest) {
			break_links.append(link_index);
			continue;
		}
		if (distance <= 0.000001) continue;
		const double inverse = 1.0 / distance;
		const double nx = dx * inverse;
		const double ny = dy * inverse;
		double rel_vx;
		double rel_vy;
		if (use_velocity) {
			// v0.65.0：显式速度模型下按**速度**消相对速度。旧实现调位置 ——
			// 位置被拉回，但速度还在，下一 tick 继续推离，连接稳态因此比静息距大 15%。
			rel_vx = static_cast<double>(next_vel_x[b]) - static_cast<double>(next_vel_x[a]);
			rel_vy = static_cast<double>(next_vel_y[b]) - static_cast<double>(next_vel_y[a]);
			const double along = (rel_vx * nx + rel_vy * ny) * velocity_damping * 0.5;
			next_vel_x.set(a, static_cast<double>(next_vel_x[a]) + nx * along);
			next_vel_y.set(a, static_cast<double>(next_vel_y[a]) + ny * along);
			next_vel_x.set(b, static_cast<double>(next_vel_x[b]) - nx * along);
			next_vel_y.set(b, static_cast<double>(next_vel_y[b]) - ny * along);
		} else {
			rel_vx = (static_cast<double>(next_pos_x[b]) - static_cast<double>(next_prev_x[b])) -
					(static_cast<double>(next_pos_x[a]) - static_cast<double>(next_prev_x[a]));
			rel_vy = (static_cast<double>(next_pos_y[b]) - static_cast<double>(next_prev_y[b])) -
					(static_cast<double>(next_pos_y[a]) - static_cast<double>(next_prev_y[a]));
			// 位置版保留 v0.52 的 0.12：旧路径的 `rel_v` 是「整段位移」，1.0 会直接过冲。
			const double along = (rel_vx * nx + rel_vy * ny) * 0.12 * 0.5;
			next_pos_x.set(a, static_cast<double>(next_pos_x[a]) + nx * along);
			next_pos_y.set(a, static_cast<double>(next_pos_y[a]) + ny * along);
			next_pos_x.set(b, static_cast<double>(next_pos_x[b]) - nx * along);
			next_pos_y.set(b, static_cast<double>(next_pos_y[b]) - ny * along);
		}
	}
	Dictionary result;
	result["pos_x"] = next_pos_x;
	result["spin"] = next_spin;
	result["vel_x"] = next_vel_x;
	result["vel_y"] = next_vel_y;
	result["pos_y"] = next_pos_y;
	result["prev_x"] = next_prev_x;
	result["prev_y"] = next_prev_y;
	result["orientation"] = next_orientation;
	result["break_links"] = break_links;
	return result;
}

// v0.52.1: 每 tick 派生连接静止长度。逐位同序于 GDScript 回退：
//   radius = cell_radius * radius_scale（缺省 1.0）
//   rest   = r_a + r_b - 2 * gap_ratio * min(r_a, r_b) + offset（缺省 0.0）
// 全程 double 计算、写回 float32，与 derive_link_rest_lengths 的 GDScript 版本一致。
PackedFloat32Array CellSpatial::derive_link_rest_lengths(
		const PackedFloat32Array &radius_scales,
		const PackedInt32Array &link_a, const PackedInt32Array &link_b,
		const PackedFloat32Array &link_offsets, double cell_radius,
		double gap_ratio) {
	const int link_count = link_a.size();
	PackedFloat32Array rest;
	rest.resize(link_count);
	if (link_count <= 0) {
		return rest;
	}
	const float *scales = radius_scales.ptr();
	const int scale_count = radius_scales.size();
	const int *la = link_a.ptr();
	const int *lb = link_b.ptr();
	const float *offsets = link_offsets.ptr();
	const int offset_count = link_offsets.size();
	float *out = rest.ptrw();
	const double base_radius = cell_radius;
	for (int i = 0; i < link_count; ++i) {
		const int a = la[i];
		const int b = lb[i];
		const double scale_a = (a >= 0 && a < scale_count)
				? static_cast<double>(scales[a]) : 1.0;
		const double scale_b = (b >= 0 && b < scale_count)
				? static_cast<double>(scales[b]) : 1.0;
		const double radius_a = base_radius * scale_a;
		const double radius_b = base_radius * scale_b;
		const double min_radius = radius_a < radius_b ? radius_a : radius_b;
		const double offset = (i < offset_count) ? static_cast<double>(offsets[i]) : 0.0;
		out[i] = static_cast<float>(radius_a + radius_b -
				2.0 * gap_ratio * min_radius + 2.0 * kLinkLengthRatio * min_radius + offset);
	}
	return rest;
}

// v0.48.0: 整场镜像查表。逐位复刻 SAMPLE_SOURCE 的索引推导：
//   normalized = (position - (center - vec2(radius))) / (2.0 * radius)
//   grid = ivec2(clamp(floor(normalized * resolution), 0, resolution - 1))
// 关键在于**全程 float32**。GDScript 的 float 是 double，而 Vector2 分量是 float32，
// `normalized.x * resolution` 在 GDScript 里会被提升成 double 乘法；resolution 为 32/64
// 这类 2 的幂时结果相同，但一旦改成非 2 的幂就会和 shader 分叉。这里统一用 float，
// 与 shader 的运算顺序和精度完全一致，因此镜像查表与 GPU dispatch 采样逐位相等。
PackedFloat32Array CellSpatial::sample_fields_nearest(const PackedFloat32Array &field_flat,
		const PackedFloat32Array &positions, int32_t resolution,
		const Vector2 &center, double radius) {
	PackedFloat32Array result;
	const int64_t position_count = positions.size() / 2;
	result.resize(position_count * CHANNEL_COUNT_FOR_SAMPLING);
	if (position_count <= 0 || resolution < 2) {
		return result;
	}
	const int64_t plane = static_cast<int64_t>(resolution) * static_cast<int64_t>(resolution);
	if (field_flat.size() < plane * CHANNEL_COUNT_FOR_SAMPLING) {
		result.resize(0);
		return result;
	}
	const float *field = field_flat.ptr();
	const float *pos = positions.ptr();
	float *out = result.ptrw();
	const float radius_f = static_cast<float>(radius);
	const float base_x = static_cast<float>(center.x) - radius_f;
	const float base_y = static_cast<float>(center.y) - radius_f;
	const float span = 2.0f * radius_f;
	const float resolution_f = static_cast<float>(resolution);
	const int max_grid = resolution - 1;
	for (int64_t i = 0; i < position_count; ++i) {
		const float normalized_x = (pos[i * 2] - base_x) / span;
		const float normalized_y = (pos[i * 2 + 1] - base_y) / span;
		int grid_x = static_cast<int>(std::floor(normalized_x * resolution_f));
		int grid_y = static_cast<int>(std::floor(normalized_y * resolution_f));
		if (grid_x < 0) {
			grid_x = 0;
		} else if (grid_x > max_grid) {
			grid_x = max_grid;
		}
		if (grid_y < 0) {
			grid_y = 0;
		} else if (grid_y > max_grid) {
			grid_y = max_grid;
		}
		const int64_t local_index = static_cast<int64_t>(grid_y) * resolution + grid_x;
		for (int channel = 0; channel < CHANNEL_COUNT_FOR_SAMPLING; ++channel) {
			out[i * CHANNEL_COUNT_FOR_SAMPLING + channel] = field[channel * plane + local_index];
		}
	}
	return result;
}


Dictionary CellSpatial::get_nan_trace() const {
	Dictionary result;
	result["valid"] = g_nan_trace.valid;
	result["cell"] = g_nan_trace.cell;
	result["stage"] = g_nan_trace.stage;
	result["x"] = g_nan_trace.x;
	result["y"] = g_nan_trace.y;
	result["vx"] = g_nan_trace.vx;
	result["vy"] = g_nan_trace.vy;
	result["correction"] = g_nan_trace.correction;
	result["rest"] = g_nan_trace.extra;
	return result;
}

void CellSpatial::reset_nan_trace() {
	g_nan_trace = NanTraceSlot();
}

void CellSpatial::_bind_methods() {
	ClassDB::bind_method(D_METHOD("build_neighbor_csr", "pos_x", "pos_y", "alive", "cell_size"),
			&CellSpatial::build_neighbor_csr);	ClassDB::bind_method(D_METHOD("collect_inputs_batch", "energies", "alive", "types", "fields_flat", "sample_indices", "neighbor_offsets", "neighbor_values", "energy_max"),
			&CellSpatial::collect_inputs_batch);
	ClassDB::bind_method(D_METHOD("collect_inputs_grid", "pos_x", "pos_y", "energies", "alive", "types", "fields_flat", "sample_indices", "cell_size", "energy_max", "field_baseline", "field_scale"),
			&CellSpatial::collect_inputs_grid,
			DEFVAL(PackedFloat32Array()), DEFVAL(PackedFloat32Array()));
	ClassDB::bind_method(D_METHOD("resolve_collisions", "pos_x", "pos_y", "alive", "radius_scales", "stiffnesses", "cell_radius", "cell_size", "iterations"),
			&CellSpatial::resolve_collisions);
	ClassDB::bind_method(D_METHOD("resolve_collisions_soft", "pos_x", "pos_y", "alive", "radius_scales", "stiffnesses", "cell_radius", "cell_size", "softness", "link_a", "link_b", "link_gap_ratio", "link_length_ratio"),
			&CellSpatial::resolve_collisions_soft,
			DEFVAL(0.4), DEFVAL(0.15));
	ClassDB::bind_method(D_METHOD("get_nan_trace"), &CellSpatial::get_nan_trace);
	ClassDB::bind_method(D_METHOD("reset_nan_trace"), &CellSpatial::reset_nan_trace);
	ClassDB::bind_method(D_METHOD("accumulate_contact_forces", "pos_x", "pos_y", "alive", "radius_scales", "stiffnesses", "cell_radius", "cell_size", "link_a", "link_b", "contact_stiffness", "dt", "link_gap_ratio", "link_length_ratio", "prev_x", "prev_y", "spin", "spin_coupling"),
			&CellSpatial::accumulate_contact_forces,
			DEFVAL(1.0), DEFVAL(1.0 / 60.0), DEFVAL(0.4), DEFVAL(0.15),
			DEFVAL(PackedFloat64Array()), DEFVAL(PackedFloat64Array()),
			DEFVAL(PackedFloat64Array()), DEFVAL(0.15));
	ClassDB::bind_method(D_METHOD("step_verlet_and_links", "pos_x", "pos_y", "prev_x", "prev_y", "alive", "link_a", "link_b", "link_offsets", "link_counts", "orientations", "local_a", "local_b", "radius_scales", "cell_radius", "gap_ratio", "damping", "constraint_iterations", "stiffness", "harden_gain", "harden_ratio", "velocity_damping", "tear_ratio", "rotation_gain", "rotation_max_step", "impulse_x", "impulse_y", "spin_impulse", "spin", "spin_damping", "vel_x", "vel_y"),
			&CellSpatial::step_verlet_and_links,
			DEFVAL(PackedFloat32Array()), DEFVAL(PackedFloat32Array()),
			DEFVAL(PackedFloat32Array()), DEFVAL(PackedFloat64Array()),
			DEFVAL(0.96), DEFVAL(PackedFloat64Array()), DEFVAL(PackedFloat64Array()));
	ClassDB::bind_method(D_METHOD("sample_fields_nearest", "field_flat", "positions", "resolution", "center", "radius"),
			&CellSpatial::sample_fields_nearest);
	ClassDB::bind_method(D_METHOD("derive_link_rest_lengths", "radius_scales", "link_a", "link_b", "link_offsets", "cell_radius", "gap_ratio"),
			&CellSpatial::derive_link_rest_lengths);
}
