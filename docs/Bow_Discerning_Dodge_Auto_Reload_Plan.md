# 弓箭看破回避自动补瓶 Mod 技术规划与设计文档（最终版）

> 适用游戏：Monster Hunter Wilds（怪物猎人：荒野）  
> 已验证环境：游戏 `ver.1.043` / REFramework `v1.5.9.1+442-f59350b3`  
> 实现技术：**纯 REFramework 单文件 Lua 脚本**（无需额外框架、无需修改 `.pak` / `.user.3` 二进制文件）  
> 开源协议：[GNU General Public License v3.0](../LICENSE)  
> 正式脚本：`reframework/autorun/bow_mikiri_auto_reload.lua`  
> 配置文件：`reframework/data/bow_mikiri_auto_reload.json`（运行后自动生成）

---

## 1. 技术选型与架构结论

1. **纯 REFramework Lua 单文件实现**：触发事件、选瓶读取、运行时瓶子参数、技巧箭槽扣减、瓶数写入、ImGui 面板与 JSON 持久化全部通过 REFramework 原生 API 完成，不依赖任何第三方脚本库或二进制 `.user.3` / `.rcol` 替换，天然兼容改瓶数/改耗槽 Mod 及官方版本更新。
2. **原生事件驱动，零轮询开销**：基于 `app.cHunterWp11Handling:doMikiriSuccess` 的 Post-Hook 精确触发，日常非看破帧零计算开销。

---

## 2. 运行时逆向实锤 API 清单与排雷记录

### 2.1 核心引擎 API（已在训练场实机验证）

| 功能模块 | 托管类 | 已验证字段 / 方法签名 | 说明 |
|---|---|---|---|
| **看破回避触发（主 Hook）** | `app.cHunterWp11Handling` | **`doMikiriSuccess(System.Boolean, System.Boolean)`**（Post-Hook） | 该方法执行结束的**同一帧**，技巧箭槽已完成普通看破 `+10.0` / 强看破 `+25.0` 的回复（满槽自然截断于 `100.0`），随后下一帧进入 `BASE 2/33 (app.Wp11Action.cJustDodge)`。Post-Hook 可 0 延迟严格保证“先回能、后补瓶”。 |
| **技巧箭槽读写** | `app.cValueHolderF`（来自 `handling:get_ArrowGauge()`） | 读：`get_Value() -> System.Single`<br>扣：**`sub(System.Single, System.Boolean) -> System.Void`**<br>兜底写入：`_Value` | 默认上限 `100.0`；`sub` 执行后校验数值变动，必要时自动回退写 `_Value` 防止静默失败。 |
| **当前选中瓶子** | `app.cHunterWp11Handling` | **`SelectedBottleItem : app.ItemDef.ID`** | `<= 0`（`0` 或 `-1`）代表选中“无瓶子”或切换瞬态；运行时优先绑定 `app.Wp11Def` 静态转换方法 `(app.ItemDef.ID) -> app.Wp11Def.BOTTLE_TYPE`，内置 `675..682 -> 1..8` 映射兜底。 |
| **当前已装填瓶子** | `app.cHunterWp11Handling` | `get_BottleType()` / `set_BottleType(app.Wp11Def.BOTTLE_TYPE)`<br>`get_BottleNum()` / `set_BottleNum(System.Int32)`<br>`set_BottleShotCount(System.Int32)`<br>`_WaitRemoveBottle : System.Boolean` | 每次射箭 `BottleNum - 1` 且 `BottleShotCount + 1`；瞬间写回时同步设置 `BottleShotCount = max(0, max_cap - new_num)` 并清理 `_WaitRemoveBottle = false`。 |
| **运行时瓶子参数表** | `app.user_data.Wp11ActionParam.cBottleParam` | `PlayerManager:get_Catalog():getWeaponActionParam(11)` → `_BottleParamData._ParamDict._entries[i].value`<br>字段：`EnumValue`（`1..8`）、`_Gauge`（默认 `30.0`）、`_SetNum`（默认 `10`） | 运行时动态读取，自动适配《Bow Ascendance》（20 瓶）等修改瓶子容量/耗槽的 Mod。 |

### 2.2 关键排雷记录
1. **避免使用 `SUB Cat=1 Idx=1` 作为看破判定**：弓箭下 `SUB 1/1` 实际为 `app.Wp11SubAction.cNothing`（空闲副动作），站立、移动、刚射时均会出现；直接 Post-Hook `doMikiriSuccess` 彻底杜绝误触与漏触。
2. **不直接调用原生 `setBottle(ItemDef.ID)`**：原生 `setBottle` 固定补满至 `_SetNum`，不支持自定义目标补瓶数与“能量不足时跳过”模式；采用原生 setter 组合 + `ArrowGauge:sub` 既保留了原版跨瓶余量折抵体验，又能实现完全精确的数量与能量对齐。

---

## 3. 需求规格与结算数学模型

### 3.1 安全过滤与生命周期
- **联机安全**：在 `doMikiriSuccess` Pre-Hook 中校验 `args[2]` 地址严格等于本地 `MasterPlayer` 的 `hunter:get_WeaponHandling():get_address()`，并通过 `thread.get_hook_storage()` 传递到 Post-Hook，确保联机其他弓箭手队友看破绝不影响本地。
- **战斗状态校验**：仅当 `get_IsMaster() == true`、`get_IsUserControl() == true`、`get_WeaponType() == 11`、`get_IsWeaponOn() == true` 且 `get_IsPorterRiding() ~= true` 时生效。
- **防抖与任务重置**：`0.25s` 防抖防止极短时间内多段碰撞重复扣槽；Hook `app.cQuestPlaying:enter` 与 `app.cQuestResult:enter` 在任务起止时重置防抖计时。

### 3.2 结算顺序与目标瓶子规则
1. **无硬直静默装填**：不请求装瓶动作、不打断蓄力步位移与蓄力等级，且**不附加额外音效与特效**。
2. **先回能、后补瓶**：Post-Hook 中读取的 `ArrowGauge` 已包含本次看破回避的能量回复（满槽溢出按原版机制直接舍弃）。
3. **永远以当前选中瓶子 `sel_type` 为目标**：
   - 若 `SelectedBottleItem <= 0`（选中“无瓶子”）或无有效参数 → 跳过，保留原瓶不动。
   - **同瓶补填**（`cur_type == sel_type` 且 `cur_num > 0`）：`is_switch = false`，`base_num = cur_num`；仅当 **`base_num <= cfg.trigger_threshold`** 时触发。
   - **空瓶装填**（`cur_type == 0` 或 `cur_num <= 0`）：`is_switch = false`，`base_num = 0`。
   - **跨瓶切换（原版余量折抵）**（`cur_type ~= 0` 且 `cur_num > 0` 且 `cur_type ~= sel_type`）：`is_switch = true`，不受同瓶阈值限制，先将原瓶余量无损折抵为新瓶基础发数（`0` 耗能）：
     $$\text{base\_num} = \min\left(\text{max\_cap},\ \left\lfloor\frac{\text{cur\_num} \times \text{cur\_unit\_cost} + 10^{-4}}{\text{target\_unit\_cost}}\right\rfloor\right)$$
     （原版各瓶单价同为 `3.0` 时，`base_num == min(cur_num, max_cap)`）。

### 3.3 能量—瓶数严格对齐公式
设目标瓶子运行时参数为 `max_cap = _SetNum`、`target_unit_cost = _Gauge / _SetNum`：
- 本次最多需要新增的发数：
  $$\text{needed} = \min(\text{cfg.refill\_amount},\ \max(0,\ \text{max\_cap} - \text{base\_num}))$$
- 当前能量可购最大整数发数：
  $$\text{affordable} = \left\lfloor\frac{\text{cur\_gauge} + 10^{-4}}{\text{target\_unit\_cost}}\right\rfloor$$
- **能量不足策略**：
  - **尽量补（默认，`MODE_PARTIAL`）**：`actual_add = min(needed, affordable)`；
  - **不足跳过（可选，`MODE_SKIP`）**：若 `affordable < needed` 则直接跳过（不切瓶、不补瓶、不扣槽）。
- 若 `not is_switch and actual_add <= 0` → 跳过；否则执行扣槽 `actual_cost = actual_add * target_unit_cost` 并写入 `new_num = base_num + actual_add`。

---

## 4. 仓库结构与脚本模块划分

### 4.1 仓库文件结构
```text
bow_mikiri_auto_reload/
├── LICENSE
├── README.md
├── docs/
│   ├── Bow_Discerning_Dodge_Auto_Reload_Plan.md
│   └── probe_bow_mikiri.lua           -- 仅开发/版本适配用只读探针（普通玩家勿放进 autorun）
└── reframework/
    └── autorun/
        └── bow_mikiri_auto_reload.lua
```

### 4.2 脚本内部模块
```text
reframework/autorun/bow_mikiri_auto_reload.lua
├── 1. Config            -- 默认配置、JSON 自动读写、re.on_config_save
├── 2. Runtime Resolvers -- ItemDef.ID -> BOTTLE_TYPE 映射、_BottleParamData 动态读取、MasterPlayer 弓校验
├── 3. Auto-Reload Core  -- 同瓶阈值 / 跨瓶原版折抵 / 能量对齐计算 / 原生写回
├── 4. Hooks             -- doMikiriSuccess Post-Hook、cQuestPlaying / cQuestResult 重置
└── 5. Settings UI       -- 极简中文 REFramework 控制面板
```

### 4.3 控制面板布局
```text
▼ 弓箭看破回避自动补瓶 (Bow Mikiri Auto Reload)
  [x] 启用 Mod
  同瓶触发阈值（剩余 <= N 发）：[===|-------] 3
  单次目标补瓶数量：            [=======|---] 10
  能量不足目标数时：            [ 按现有能量尽量补（默认） v ]
  [ 恢复默认 ]
```
