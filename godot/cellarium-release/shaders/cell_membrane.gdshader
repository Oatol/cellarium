shader_type canvas_item;
render_mode blend_mix, unshaded;

// v0.52.0 第二步原型：对齐 Cell Lab 的「每对象固定顶点 + fragment 造形」。
// 每个细胞只提交一个 quad（6 顶点），圆/内膜/核/细胞器/接触弦全部在这里算，
// 因此 per-cell 顶点数恒定，细胞数只影响实例数，不影响管线。
//
// 每细胞参数放在一张 RGBA32F 的纹理里，每细胞占 PARAM_TEXELS 个 texel：
//   +0 : body rgb + a
//   +1 : outline rgb + a
//   +2 : nucleus rgb + a
//   +3 : organelle rgb + 细胞器数量
//   +4..+15 : 最多 12 条接触弦，**每条独占一个 texel**（a.xy, b.xy）
//   +16..+20: 5 个细胞器 (局部偏移 xy, 半径比例)
//   +21..+31: 保留
//
// v0.57.0：**取消接触弦裁剪**，改回 Cell Lab 官方版的观感 —— 每个细胞都是完整圆，
// 两个细胞重叠的地方是两条膜弧自然交叉（官方版视频逐帧确认：没有平切壁、没有多边形）。
// 旧的「共弦膜」把细胞在相交弦处切平，1.2~1.6r 的嵌入深度下必然把细胞切成内切多边形，
// 密排时整片变成蜂窝/碎玻璃。弦数据仍由原生侧生成（`CellPolygonBatchRenderer` 兜底路径
// 与 `PreviewWorld` 快照在用），本 shader 不再消费。
//
// 每细胞参数放在一张 RGBA32F 的纹理里，每细胞占 PARAM_TEXELS 个 texel：
//   +0 : body rgb + a
//   +1 : outline rgb + a
//   +2 : nucleus rgb + a
//   +3 : organelle rgb + 细胞器数量
//   +4..+15 : 最多 12 条接触弦（保留槽位，shader 不再采样）
//   +16..+20: 5 个细胞器 (局部偏移 xy, 半径比例)
//   +21..+31: 保留
//
// v0.56.0：旧布局把 2 条弦塞进同一个 texel（a.xy 与 b.zw 各算一条），但一个 texel
// 只有 vec4 = 两个 vec2 = **正好一条弦**，后写的那条会把先写的整条覆盖掉。

const int PARAM_TEXELS = 32;
const int MAX_CHORDS = 12;
const int MAX_ORGANELLES = 5;
const int CHORD_TEXEL_FIRST = 4;
const int ORGANELLE_TEXEL_FIRST = 16;

uniform sampler2D cell_params : filter_nearest, repeat_disable;
uniform int cell_count = 1;
// 参数纹理是二维的：每行 tex_width 个 texel、共 tex_rows 行，每细胞占 PARAM_TEXELS 个
// 连续 texel（cells_per_row = tex_width / PARAM_TEXELS）。
// v0.54.0：原先用「1 行超宽纹理」，4000 细胞时宽度 = 65536 texel，超过 GL 的
// 最大纹理尺寸（通常 16384）→ 上传失败 → 采样器绑到默认白纹理 → 细胞全变纯白。
uniform float tex_width = 2048.0;
uniform float tex_rows = 1.0;
uniform float cells_per_row = 128.0;
// quad 相对细胞直径的放大倍数。shader 把 UV 映射回「1.0 = 细胞半径」，
// 多出来的这一圈留给轮廓与外发光，否则轮廓会被 quad 直边切掉（画成八边形）。
uniform float cell_pad = 1.30;
// 以下都是「半径归一化」后的局部单位（1.0 = 细胞半径）。
// v0.57.0：膜从「跨在半径上的细线」改成「向内占 0.18 的实心带」，外沿即细胞边界。
uniform float outline_width = 0.18;
uniform float inner_ring_radius = 0.62;
uniform float inner_ring_width = 0.05;
uniform float nucleus_radius = 0.15;

varying vec4 v_custom;

void vertex() {
	v_custom = INSTANCE_CUSTOM;
}

vec4 fetch4(float cell_index, int offset) {
	float row = floor(cell_index / cells_per_row);
	float col = (cell_index - row * cells_per_row) * float(PARAM_TEXELS) + float(offset);
	return texture(cell_params, vec2((col + 0.5) / tex_width, (row + 0.5) / tex_rows));
}

// 直线 a-b 把平面分成两侧；保留包含原点的那一侧，返回该侧的半平面距离。
// v0.57.0 起本 shader 不再做弦裁剪，保留该函数供 `ContactChordProbe` 的布局契约与
// 后续需要时复用（shader 编译器会裁掉未引用的函数）。
float half_plane(vec2 p, vec2 a, vec2 b) {
	vec2 ab = b - a;
	if (dot(ab, ab) < 1e-8) {
		return -1e9; // 空槽：不参与裁剪
	}
	vec2 n = normalize(vec2(-ab.y, ab.x));
	// 保留包含原点的那一侧：要求 dot(origin - a, n) <= 0，否则把法线翻过来。
	if (dot(-a, n) > 0.0) {
		n = -n;
	}
	return dot(p - a, n);
}

void over(inout vec3 rgb, inout float alpha, vec4 src) {
	float out_a = src.a + alpha * (1.0 - src.a);
	if (out_a > 0.00001) {
		rgb = (src.rgb * src.a + rgb * alpha * (1.0 - src.a)) / out_a;
	}
	alpha = out_a;
}

void fragment() {
	float cell_index = floor(v_custom.x + 0.5);
	// v0.54.0：quad 比细胞大 cell_pad 倍，这里把 UV 折回「1.0 = 细胞半径」，
	// 于是轮廓/发光的溢出部分仍在 quad 内，不会被直边裁成八边形。
	vec2 p = (UV - 0.5) * 2.0 * cell_pad;

	// 有符号距离：只有圆。v0.57.0 起不再叠加接触弦的半平面 —— 细胞是完整圆，
	// 重叠处让两条膜弧自然交叉（Cell Lab 官方版的做法）。
	float sd = length(p) - 1.0;

	// 抗锯齿带宽。上限 0.22 保证轮廓外沿永远落在 quad 内（cell_pad - 1.0 = 0.30）。
	float aa = min(max(fwidth(sd), 0.0015) * 1.2, 0.22);

	vec4 body_color = fetch4(cell_index, 0);
	vec4 outline_color = fetch4(cell_index, 1);
	vec4 nucleus_color = fetch4(cell_index, 2);
	vec4 organelle_color = fetch4(cell_index, 3);

	vec3 rgb = vec3(0.0);
	float alpha = 0.0;

	// 细胞体：完整圆，半透明填充。重叠时多层叠加，和 Cell Lab 一致。
	float body_mask = 1.0 - smoothstep(-aa, aa, sd);
	over(rgb, alpha, vec4(body_color.rgb, body_color.a * body_mask));

	// 细胞膜：**粗带**，外沿正好落在半径上（sd = 0），向内占 outline_width。
	// v0.57.0：原来是跨在半径上的细线（半宽 0.07），看起来像线框；官方版是占
	// 半径 ~0.15 的实心带，外沿即细胞边界。
	float band_center = -outline_width * 0.5;
	float band_mask = 1.0 - smoothstep(outline_width * 0.5, outline_width * 0.5 + aa,
		abs(sd - band_center));
	over(rgb, alpha, vec4(outline_color.rgb, outline_color.a * band_mask));

	// 内膜环：只在体内显示
	float ring_sd = abs(length(p) - inner_ring_radius);
	float ring_mask = 1.0 - smoothstep(inner_ring_width, inner_ring_width + aa, ring_sd);
	ring_mask *= 1.0 - smoothstep(-aa, aa, sd);
	over(rgb, alpha, vec4(outline_color.rgb, outline_color.a * 0.45 * ring_mask));

	// 细胞核
	float nucleus_mask = 1.0 - smoothstep(nucleus_radius, nucleus_radius + aa, length(p));
	nucleus_mask *= 1.0 - smoothstep(-aa, aa, sd);
	over(rgb, alpha, vec4(nucleus_color.rgb, nucleus_color.a * nucleus_mask));

	// 细胞器：5 个固定局部偏移的小圆
	int organelle_count = int(floor(organelle_color.a * 255.0 + 0.5));
	for (int k = 0; k < MAX_ORGANELLES; k++) {
		if (k >= organelle_count) {
			break;
		}
		vec4 slot = fetch4(cell_index, ORGANELLE_TEXEL_FIRST + k);
		float r = max(slot.z, 0.01);
		float d = length(p - slot.xy) - r;
		float m = 1.0 - smoothstep(-aa, aa, d);
		m *= 1.0 - smoothstep(-aa, aa, sd);
		over(rgb, alpha, vec4(organelle_color.rgb, 0.72 * m));
	}

	COLOR = vec4(rgb, alpha);
}
