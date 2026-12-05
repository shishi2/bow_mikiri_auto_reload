# 弓箭看破回避自动补瓶 (Bow Mikiri Auto Reload)

适用于 **《怪物猎人：荒野》（Monster Hunter Wilds）** 的纯 **REFramework Lua** 脚本 Mod。  
在弓箭使用蓄力步成功触发**看破回避（普通看破 / 强看破）**时，自动消耗对应的技巧箭槽能量，**无硬直瞬间装填当前选中的瓶子**，无需打断输出节奏。

---

## 核心特性

- **原生零硬直触发**：Hook `app.cHunterWp11Handling:doMikiriSuccess`（Post-Hook），仅在真正触发看破回避时生效；不播放装瓶动作、不打断蓄力步与刚射派生、不重置蓄力等级。
- **严格“先回能、后补瓶”**：先由游戏本体完成本次看破回避的技巧箭槽回复（普通看破 `+10` / 强看破 `+25`，满槽按原版自然溢出），再以最新能量结算补瓶。
- **以当前选中瓶子为准**：
  - **同瓶补填**：仅当当前瓶子剩余发数 **`≤` 触发阈值** 时触发补瓶。
  - **跨瓶切换**：战斗中按键切换选中了另一种瓶子时，即使原瓶仍有剩余，看破回避也会直接切换覆盖为新选中的瓶子，并**按荒野原版规则自动折抵原瓶剩余发数**（例如 `6/10` 贯穿瓶切毒瓶补至 `10/10` 仅消耗 `4` 发能量 `12.0`；`10/10` 满瓶切瓶耗能 `0`）。
  - **选中“无瓶子”时**：自动跳过，不清空原瓶、不扣能量。
- **能量—瓶数严格对齐**：
  - 实时读取游戏内各瓶子的单组发数与耗槽值计算单瓶能耗（原版 `30.0 / 10 = 3.0` 能量/发）；
  - 永不多扣（如剩 `8/10` 仅补 `2` 发、只扣 `6.0` 能量），永不白嫖（如能量只够 `3` 发则最多只补 `3` 发或按模式跳过）。
- **轻量、联机安全、高兼容**：
  - 纯 REFramework 单文件 Lua，不修改任何 `.pak` / `.user.3` 文件；
  - 动态读取运行时瓶子参数，天然兼容《Bow Ascendance》（20 瓶）等瓶子容量/耗槽 Mod；
  - 严格限定本地玩家（`MasterPlayer`）持弓拔刀且非骑乘状态，联机不影响他人、不会被队友触发。

---

## 前置需求与验证环境

- [REFramework (Monster Hunter Wilds)](https://www.nexusmods.com/monsterhunterwilds/mods/93)
- **已验证可用环境**：
  - 《怪物猎人：荒野》：`ver.1.043`
  - REFramework：`v1.5.9.1+442-f59350b3`

---

## 安装方法

1. 确保游戏根目录已正确安装 **REFramework**。
2. 将本目录下的 `reframework` 文件夹直接复制到《怪物猎人：荒野》游戏根目录（与 `MonsterHunterWilds.exe` 同级）并合并：
   ```text
   <MonsterHunterWilds游戏根目录>/
   └── reframework/
       └── autorun/
           └── bow_mikiri_auto_reload.lua
   ```
3. 启动游戏即可自动生效。配置文件会自动保存至 `reframework/data/bow_mikiri_auto_reload.json`。

---

## 游戏内配置

按 `Insert` 打开 REFramework 菜单 → **Script Generated UI** → **弓箭看破回避自动补瓶 (Bow Mikiri Auto Reload)**：

| 选项 | 默认值 | 说明 |
|---|---|---|
| **启用 Mod** | 开启 | Mod 总开关 |
| **同瓶触发阈值（剩余 <= N 发）** | `3` | 同种瓶子仅当剩余发数 `≤ N` 时触发补瓶；设为 `0` 表示仅空瓶或切瓶时触发 |
| **单次目标补瓶数量** | `10` | 每次看破回避最多补充的发数（上限随当前游戏瓶子最大容量自动同步） |
| **能量不足目标数时** | `按现有能量尽量补` | 可选：<br>• **按现有能量尽量补**：当前能量够补几发就补几发，并只扣对应能量<br>• **能量不足目标补瓶数时跳过**：能量不够补齐本次所需发数时放弃补瓶、保留原状 |
| **恢复默认** | — | 一键重置所有配置为默认值 |

---

## 结算示例（按原版 `30.0 能量 / 10 瓶 = 3.0 能量/发`）

| 场景 | 已装填 | 当前选中 | 看破回能后能量 | 配置 | 最终结果 |
|---|---|---|---|---|---|
| 同瓶常规补满 | 强击 `2/10` | 强击 | `45.0` | 阈值 `≤ 3` / 目标 `10` / 尽量补 | 补 `+8` 发（变 `10/10`），仅扣 `24.0`（剩 `21.0`） |
| 能量不足目标数（尽量补） | 无 `0/10` | 接击 | `10.0` | 阈值 `≤ 3` / 目标 `10` / 尽量补 | 补 `+3` 发（变 `3/10`），扣 `9.0`（剩 `1.0`） |
| 能量不足目标数（跳过） | 无 `0/10` | 接击 | `10.0` | 阈值 `≤ 3` / 目标 `10` / 跳过 | 不补瓶、不扣能量 |
| 战斗中切瓶（原版折抵） | 贯穿 `6/10` | 毒瓶 | `30.0` | 阈值 `≤ 3` / 目标 `10` / 尽量补 | 原余量折抵 `6` 发 + 补 `4` 发 = 毒瓶 `10/10`，仅扣 `12.0` |
| 满瓶切瓶（原版折抵） | 贯穿 `10/10` | 毒瓶 | `0.0` | 阈值 `≤ 3` / 目标 `10` / 尽量补 | 抵扣 `10` 发 + 补 `0` 发 = 毒瓶 `10/10`，扣 `0.0` |

---

## 卸载方法

直接删除游戏目录下的以下两个文件即可：
- `reframework/autorun/bow_mikiri_auto_reload.lua`
- `reframework/data/bow_mikiri_auto_reload.json`（可选）

---

## 开发与逆向资料（普通玩家无需安装）

`docs/` 目录下附带了本 Mod 的技术设计与排查资料，供其他开发者参考或在游戏大版本更新后重新核对字段：

- [docs/Bow_Discerning_Dodge_Auto_Reload_Plan.md](./docs/Bow_Discerning_Dodge_Auto_Reload_Plan.md)：架构设计、已验证的 `Wp11` 运行时 API 与结算公式文档。
- [docs/probe_bow_mikiri.lua](./docs/probe_bow_mikiri.lua)：**只读** TDB 元数据与看破/装瓶时序探针脚本（不修改任何游戏数值；仅在调试或适配未来游戏更新时临时放入 `reframework/autorun/` 使用，日志输出至 `re2_framework_log.txt` 与 `reframework/data/probe_bow_mikiri_report.json`）。

---

## 致谢 (Credits)

本 Mod 的开发离不开以下开源项目与社区 Mod 的启发与技术参考，特此感谢：

- **praydog** — [REFramework](https://github.com/praydog/REFramework)（[Nexus Mods #93](https://www.nexusmods.com/monsterhunterwilds/mods/93)）：核心运行框架与 Lua SDK。
- **Bow Ascendance - 20 Coatings and Swallow Reload**（[Nexus Mods #4934](https://www.nexusmods.com/monsterhunterwilds/mods/4934)）：参考了弓箭运行时瓶子参数表（`_BottleParamData`）读取与武器状态判定实现。
- **Abeelha** — [AutoDodge - AutoGuard](https://github.com/Abeelha/MHW_AutoDodge_AutoGuard)（[Nexus Mods #4275](https://www.nexusmods.com/monsterhunterwilds/mods/4275)）：参考了弓箭回避动作定位与拔刀/骑乘状态安全过滤思路。
- **dtlnor** — [mhws-rcol-record](https://github.com/dtlnor/mhws-rcol-record)：参考了 `Wp11` 内部参数命名与数值结构。

---

## 开源协议 (License)

本项目基于 **[GNU General Public License v3.0 (GPL-3.0)](./LICENSE)** 开源：

- 你可以自由使用、学习、修改与再分发本项目代码；
- 任何基于本项目的修改版本或衍生作品在对外分发时，**必须保留原作者署名并同样以 GPL-3.0 协议开源**；
- **额外运行许可（Additional Permission）**：明确允许用户将本 Mod 脚本与《怪物猎人：荒野》（*Monster Hunter Wilds*）及 **REFramework** 配合运行。

完整协议文本请参阅 [LICENSE](./LICENSE)。
