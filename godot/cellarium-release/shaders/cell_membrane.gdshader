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
// v0.59.0 契约（弦裁剪与静息距是一套东西，不要单独改其中一个）：
//   1. 物理静息距按 Cell Lab 两式联立解得 **≈1.5r**（`CellPhysics.LINK_LENGTH_RATIO = 0.15`），
//      不是 2r。2r 是「表面相切、零接触面」，与官方形态不符。
//   2. 在这个重叠深度下按**共享弦**把细胞切平 —— 切面落在圆心外 0.75r 处，
//      两边共享同一对端点，于是接触面是一条严格的平直边界。
//   3. 只切这一刀，不叠加多条弦去凑多边形（v0.56.0 的多边形观感来自弦被覆盖，不是来自裁剪）。
//   4. 切出来的是「圆弧 + 直边」：`sd = max(圆, 每条弦的半平面)`，膜带/内膜/核/细胞器
//      全部跟着 `sd` 走，所以平直边上也有膜。
//   5. **切面必须原样落在共享弦上，不许平移**。两个细胞的弦端点换算到世界坐标是同一对点，
//      任何按「本细胞圆心到弦的距离」做的钳制都会让两侧切面错开，接触面裂成两条。
//      拥挤到弦穿过圆心附近时，正确做法是修物理（别让细胞压那么深），不是改这里的几何。
//   6. **局部坐标 `p` 必须与世界同向（y 向下）**。弦端点、细胞器偏移都来自
//      「世界坐标 − 圆心，再除以半径」，而 `QuadMesh` 的 `UV.y` 与世界 +y 反向 ——
//      必须写 `vec2(UV.x - 0.5, 0.5 - UV.y)`。写成 `UV - 0.5` 会让整张参数纹理 y 镜像：
//      竖直弦（水平排列）镜像后不变，所以闸门一直全绿；有竖直落差时弦变斜，
//      30°–75° 表现为「弦偏离」，90°（弦是水平线）直接切到对面，表现为「彻底反过来」。
//      细胞器同样被镜像（对称图形看不出来，一直上下颠倒）。见 v0.59.2。
// 参数纹理必须是二维网格（行宽 2048 = 64 细胞/行），单行超 GL_MAX_TEXTURE_SIZE 会整张
// 上传失败并绑默认白纹理，且不会自愈。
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
// 弦端点由原生侧按 Heron 相交式算出并除以本细胞半径（单位 = 1.0 即细胞半径），
// 与这里 `p` 的归一化一致，可以直接用。空槽位（全 0）返回 -1e9，不参与裁剪。
//
// v0.59.1 教训：**这里不允许对切面做任何平移/钳制**。曾加过一个
// `min_contact_depth`（把切面推到距圆心至少 0.40r）来压掉拥挤处的尖角碎片，
// 但平移量是「本细胞圆心到弦的距离」，两个细胞各算各的 —— 0.60r 的一对会被推到
// 204 与 196，接触面从**一条共享边界**变成两条错开的竖条，中间露出细胞体，
// 看起来就是「弦生成的位置和实际接触点对不上」。共享弦是硬契约，见下方契约第 2 条。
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
	//
	// v0.59.2 定案：**QuadMesh 的 UV.y 与世界 +y 反向**，必须在这里翻回来。
	// 弦端点、细胞器局部偏移都是「世界同向（y 向下）」的局部坐标（`circle_chord_local()`
	// 直接由世界坐标减去圆心再除以半径得到），如果 `p.y` 取 `UV.y - 0.5`，
	// 整张参数纹理的 y 就被镜像了 —— 竖直线（水平排列的弦）镜像后不变，所以一直没暴露；
	// 细胞有竖直落差时弦变斜，镜像成另一条线：30°–75° 表现为「弦偏离」，
	// 90° 时弦是水平线、镜像后直接切到对面，表现为「彻底反过来」。
	// 细胞器同样被镜像过（对称图形看不出来，细胞器位置一直上下颠倒）。
	vec2 p = vec2(UV.x - 0.5, 0.5 - UV.y) * 2.0 * cell_pad;

	// 有符号距离：圆 + 接触弦半平面。
	// v0.59.0：**恢复共享弦裁剪**（v0.57.0 一度删掉）。Cell Lab 的膜贴合不是「两个圆各自
	// 相切」，而是物理阶段按 Heron 相交式算出**一条公共弦**、双方共享同一对端点，
	// 每个细胞在自己的那一侧被这条弦切平 —— 于是接触面是一条严格的平直边界
	// （`CellWorld.d(int)` 写 `cell.A[]`，`a(FFFF)` 用它做膜多边形 + 解析圆弧插值）。
	// 这里是同一个几何的解析形式：`sd = max(圆, 每条弦的半平面)`，切出来的是
	// 「圆弧 + 直边」，不是多边形；膜带/内膜/核/细胞器都跟着 `sd` 走，所以平直边也有膜。
	// 空槽位（全 0）在 `half_plane()` 里返回 -1e9，不参与裁剪。
	float sd = length(p) - 1.0;
	for (int chord = 0; chord < MAX_CHORDS; chord++) {
		vec4 slot = fetch4(cell_index, CHORD_TEXEL_FIRST + chord);
		sd = max(sd, half_plane(p, slot.xy, slot.zw));
	}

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
