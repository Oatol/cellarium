# Cell Lab **Macro 版**分裂 / 黏附 / 预览指示器代码核对

> 目的：用户提供的截图与「细胞分裂预览.mp4」来自 **Macro 版**（`cell-lab-macro-beta-latest`），
> 此前所有结论都基于免费版（`cell-lab-zh`）的 `CellWorld.java`。本文逐项核对两版差异，
> 并给出本项目（cellarium）需要改的地方。
>
> 证据目录：`analysis/cell_lab_apk_extract/decompiled_macro/`
> 注意：Macro 版的大类**没有反编译成 Java**，`SimulationWorld.java` 是 **smali**（12.2 万行），
> 小类（`Gene` / `Cell` / `AdhesinLink`）才是 Java。

## 0. 类名对照

| 免费版（zh） | Macro 版 | 说明 |
| --- | --- | --- |
| `CellWorld` | `SimulationWorld` | 主模拟类；122633 行 smali |
| `CellWorld.Link`（内部类） | `AdhesinLink`（独立类，5165 字节 Java） | 连接对象，Macro 版字段多得多 |
| `Cell` | `Cell`（Java，1485 行） | 字段名被混淆成 `A0/Z0` 系列 |
| `Gene` | `Gene`（Java，1816 行） | 同上；支持 40 模式槽 |

`Cell` / `Gene` 的字段名两版完全不同，所以核对必须靠**常量与运算结构**对齐，不能靠字段名。

## 1. 分裂几何：两版**逐字节一致**

免费版 `CellWorld.e(double)`（约 1998–2035 行）与 Macro 版 `SimulationWorld` 分裂段
（smali 约 65650–66100 行）运算完全同构：

```text
d7  = cell.orientation + sign * Gene.splitAngle        // 分裂轴
d8  = cell.radius * 0.05 * 2.0                         // = 0.1 r
sign = cell.mirror ? -1 : +1

mother.pos.x -= cos(d7)*d8 + sin(tick*10.34 + 43.0)*1e-7
mother.pos.y -= sin(d7)*d8 + sin(tick*17.34 + 137.0)*1e-7
child.pos.x  += cos(d7)*d8 + sin(tick*12.34 + 13.4)*1e-7
child.pos.y  += sin(d7)*d8 + sin(tick*19.34 + 63.0)*1e-7

mother.orientation = sign * Gene.e + d7                // 只写朝向
child.orientation  = sign * Gene.f + d7
```

smali 证据（字段名映射）：

| smali | 语义 |
| --- | --- |
| `Cell;->y0:D` | 细胞朝向 `k` |
| `Cell;->q0:D` | 细胞半径 `d` |
| `Cell;->f1:Z` | 镜像标志 `y` |
| `Cell;->s:[LGene;` | 40 槽基因表 `I[]` |
| `Cell;->m:I` | 当前模式槽 `D` |
| `Cell;->r0/t0:D` | 位置 x / y |
| `Cell;->o0/p0:D` | 上一帧位置（Verlet 的 prev） |
| `Gene;->j:F` | 分裂轴相对角（免费版 `Gene.d`） |

常量 `10.34 / 43.0`、`17.34 / 137.0`、`12.34 / 13.4`、`19.34 / 63.0` 与 `1.0E-7` 在 smali 里
以 `const-wide ... 0x4024ae147ae147aeL # 10.34` 等形式出现，逐位对上。

**结论**：「形成一条线」的几何机制两版相同，不存在「Macro 版另有算法」的可能。
差异只可能来自**连接模型**与**质量/能量口径**。

## 2. 分裂建连：唯一判据就是「生成黏附素」

Macro 版分裂末尾（smali 约 68552–68700 行）：

```text
iget-boolean v1, Gene->E                      // 母细胞当前模式的「生成黏附素」
if-eqz v1, :skip
  iget v1, Cell->l                            // 母细胞当前连接数
  const/16 v13, 0x14                          // 20
  if-le v13, v1, :skip                        // 要求 20 > 母连接数
    iget v2, Cell2->l
    if-le v13, v2, :skip                      // 要求 20 > 子连接数
      // 新建 AdhesinLink（两侧各一个对象）
```

即：

```java
if (motherGene.makeAdhesin && 20 > cell.linkCount && 20 > cell2.linkCount) { ... }
```

**没有**任何按子代区分的开关，**没有**「补连到某个下限」的逻辑。

→ 本项目 v0.52 及之前的 `glue = make_glue || child1_glue || child2_glue` 与
`_apply_min_connections()` **在 Cell Lab 中都没有对应物**，是自造语义，已删除（v0.53.0）。

## 3. 新建连接存的是什么：**两侧各自的局部角**，不是世界角

Macro 版建连字段（`AdhesinLink` 为独立类，字段名未混淆）：

```text
link.active   = true                     // AdhesinLink.b
link.tick     = tick - 1                 // AdhesinLink.a
link.owner    = cellIndex
link.angleA   = d7 - mother.orientation  // AdhesinLink.c  ← 母细胞局部角
link.angleB   = (PI + d7) - child.orientation  // AdhesinLink.d ← 子细胞局部角
link.strength = motherGene.n             // AdhesinLink.k
link.length   = cell.f(5)                // AdhesinLink.l
link.stiff    = clamp(Gene.o)            // AdhesinLink.m，经 AdhesinLink.d(float)
cell.linkCount++;  cell2.linkCount++;
```

两侧 `link` / `link2` 存的是**同一对** `(c, d)`，即每个连接对象都同时知道两端各自在自己的
局部坐标系里的方位角。

**这与本项目当前的连接模型是根本差异**：`CellArray.link_angle` 只存一个世界角，且
`CellPhysics._solve_links()` **完全不读它**（`grep link_angle` 只命中存档/hash/移除路径）。
也就是说，我们的连接是**纯距离弹簧**，没有方向约束。

方向约束正是「同群体沿同一方向延续成一条线」的关键：局部角把「往哪边」锁在细胞的朝向上，
细胞转向时连接端点跟着转，链条才能整体保持直线；纯距离弹簧允许整条链屈曲成团
（v0.51.0 的 `chain_glue_on` 伸长比 18.91 vs `chain_nobehavior` 83.3 就是在补这个洞）。

### Macro 版多出来的三个黏附参数

| `AdhesinLink` 字段 | 来源 | 本项目对应 |
| --- | --- | --- |
| `k`（float） | `Gene.n` | 无（`adhesion_strength` 只是草案，不参与物理） |
| `l`（float） | `cell.f(5)` | `link_rest_length`（由半径派生） |
| `m`（float，缺省 0.125） | `clamp(Gene.o)` | 无（`adhesion_stretch` 只是草案） |

`AdhesinLink` 还有 `n/o/p` 三个布尔（`a()` 清 `o`/`p`），存档版本 `<3100` 不读，
语义未在本轮定位，暂不臆造。

## 4. 分裂比例钳制范围

Macro 版 smali（约 66000–66100 行）对 `Gene.i`（分裂质量比）做：

```text
if (ratio < 0.1f) ratio = 0.1f;
if (ratio > 0.9f) ratio = 0.9f;
```

本项目 `Genome.normalized_mode()` 用的是 `clampf(..., 0.05, 0.95)`。属小口径差异，
不影响「成团/成线」，暂不改（改了会让 `split_ratio` 极端值的旧存档读数变化）。

## 5. 分裂预览指示器（对着视频逐项核）

从 `celllabshot/细胞分裂预览.mp4`（576×1280、30fps、66.4s）抽帧确认，Macro 版预览画的是：

1. **过细胞中心、垂直于分裂轴的虚线** —— 分裂面，覆盖整个细胞。
2. **从中心沿分裂轴指向新细胞的实线箭头** —— 分裂方向。
3. **两瓣半透明子代轮廓** —— 大小差异即分裂比例。
4. 无数字标注；绿色斑点是膜上的细胞器纹理。

v0.52 及之前本项目画反了：虚线画在**沿轴方向**（子代 1 ↔ 子代 2 之间），垂直于轴的短线
才是分裂面。v0.53.0 已按视频对调，并把方向改成带箭头的实线。

「怎么形成一条线」的视频段落（4 个细胞横向排成一条线，每个细胞都是同一条竖直虚线 +
同一个水平右向箭头）对应 `Gene.d = 0`（分裂轴 = 自身朝向），与第 1 节的分裂几何一致。

## 6. 本轮结论

| 项 | 结论 |
| --- | --- |
| 分裂几何（d7 / d8 / 四个 1e-7 抖动） | 两版一致，本项目已对齐 |
| 建连判据 | Macro 只有 `make_glue` 一个布尔 → 本项目删除 `child1_glue`/`child2_glue`/`min_connections` |
| 连接存储 | Macro 存两侧局部角 + 强度 + 长度；本项目只有距离弹簧，**方向约束缺失** |
| 分裂比例钳制 | Macro 0.1–0.9，本项目 0.05–0.95（保留） |
| 预览指示器 | 虚线 = 分裂面（垂直轴），实线箭头 = 分裂轴指向新细胞；本项目已改 |

**下一步（未做）**：给连接加方向约束（局部角 + 角弹簧），这是「成团」的最后一个结构性差异。
需要先写 `LinkDirectionProbe` 量清现有纯距离弹簧下的角度漂移，再决定改法。
