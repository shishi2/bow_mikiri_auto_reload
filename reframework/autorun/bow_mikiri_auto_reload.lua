-- bow_mikiri_auto_reload.lua
-- Monster Hunter Wilds (REFramework Lua 5.4)
-- Auto-reloads the currently selected Bow coating after Discerning Dodge (Mikiri)
-- completes its native ArrowGauge recovery, with vanilla switch credit and exact
-- energy-to-coating alignment.

local MOD_KEY     = "bow_mikiri_auto_reload_v1"
local CONFIG_PATH = "bow_mikiri_auto_reload.json"
local STORAGE_KEY = MOD_KEY .. ":handling"

if _G[MOD_KEY] then return end
_G[MOD_KEY] = true

local BOW_TYPE     = 11
local DEBOUNCE_SEC = 0.25
local EPSILON      = 1e-4

local MODE_PARTIAL = 0 -- Refill as many whole coatings as current gauge affords
local MODE_SKIP    = 1 -- Skip reload when gauge cannot afford the full needed count

local ITEM_TO_BOTTLE = {
    [675] = 1, -- CLOSE
    [676] = 2, -- STRONG
    [677] = 3, -- PENETRATE
    [678] = 4, -- PARALYSE
    [679] = 5, -- POISON
    [680] = 6, -- SLEEP
    [681] = 7, -- BLAST
    [682] = 8, -- STAMINA
}

-- ============================================================================
-- Config
-- ============================================================================

local DEFAULTS = {
    enabled           = true,
    trigger_threshold = 3,
    refill_amount     = 10,
    insufficient_mode = MODE_PARTIAL,
}

local cfg = {}

local function reset_defaults()
    for k, v in pairs(DEFAULTS) do cfg[k] = v end
end

local function save_config()
    if json then pcall(json.dump_file, CONFIG_PATH, cfg) end
end

local function load_config()
    reset_defaults()
    if not json then return end
    local ok, saved = pcall(json.load_file, CONFIG_PATH)
    if ok and type(saved) == "table" then
        for k, def in pairs(DEFAULTS) do
            if type(saved[k]) == type(def) then cfg[k] = saved[k] end
        end
    else
        save_config()
    end
end

load_config()
re.on_config_save(save_config)

-- ============================================================================
-- Runtime Resolvers
-- ============================================================================

local native_item_converter = nil
local converter_checked = false

local function resolve_bottle_type(item_id)
    if type(item_id) ~= "number" or item_id <= 0 then return 0 end
    if not converter_checked then
        converter_checked = true
        pcall(function()
            local td = sdk.find_type_definition("app.Wp11Def")
            for _, m in ipairs(td and td:get_methods() or {}) do
                local pts = m:get_param_types()
                local rt = m:get_return_type()
                if m:is_static() and pts and #pts == 1 and rt
                    and pts[1]:get_full_name() == "app.ItemDef.ID"
                    and rt:get_full_name() == "app.Wp11Def.BOTTLE_TYPE" then
                    native_item_converter = m
                    break
                end
            end
        end)
    end
    if native_item_converter then
        local ok, res = pcall(function() return native_item_converter:call(nil, item_id) end)
        if ok and type(res) == "number" and res >= 1 and res <= 8 then return res end
    end
    return ITEM_TO_BOTTLE[item_id] or 0
end

-- Reads runtime _Gauge and _SetNum per coating (compatible with coating mods)
local function read_bottle_params()
    local params = {}
    pcall(function()
        local pm = sdk.get_managed_singleton("app.PlayerManager")
        local catalog = pm and pm:get_Catalog()
        local action_param = catalog and catalog:getWeaponActionParam(BOW_TYPE)
        local dict = action_param and action_param:get_field("_BottleParamData"):get_field("_ParamDict")
        local entries = dict and dict:get_field("_entries")
        local count = dict and dict:get_field("_count") or 0
        for i = 0, count - 1 do
            local val = entries[i] and entries[i]:get_field("value")
            if val then
                local btype   = val:get_field("EnumValue")
                local gauge   = val:get_field("_Gauge")
                local set_num = val:get_field("_SetNum")
                if type(btype) == "number" and type(gauge) == "number"
                    and type(set_num) == "number" and set_num > 0 then
                    params[btype] = { set_num = set_num, unit_cost = gauge / set_num }
                end
            end
        end
    end)
    return params
end

local function get_local_bow_context()
    local ok, hunter, handling = pcall(function()
        local pm = sdk.get_managed_singleton("app.PlayerManager")
        local mp = pm and pm:getMasterPlayer()
        local ch = mp and mp:get_Character()
        if not ch or not sdk.is_managed_object(ch) then return nil, nil end
        if not ch:get_IsMaster() or not ch:get_IsUserControl() then return nil, nil end
        if ch:get_WeaponType() ~= BOW_TYPE then return nil, nil end
        local wh = ch:get_WeaponHandling()
        if not wh or not sdk.is_managed_object(wh) then return ch, nil end
        return ch, wh
    end)
    if not ok then return nil, nil end
    return hunter, handling
end

local function is_valid_combat_bow(hunter)
    local ok, valid = pcall(function()
        return hunter ~= nil
            and hunter:get_IsWeaponOn() == true
            and hunter:call("get_IsPorterRiding") ~= true
    end)
    return ok and valid == true
end

-- ============================================================================
-- Auto-Reload Core (Post-Mikiri)
-- ============================================================================

local last_trigger_at = 0.0

local function perform_auto_reload(handling)
    local now = os.clock()
    if now - last_trigger_at < DEBOUNCE_SEC then return end

    local sel_type = resolve_bottle_type(handling:get_field("SelectedBottleItem"))
    if sel_type <= 0 then return end

    local params = read_bottle_params()
    local target_param = params[sel_type]
    if not target_param or target_param.unit_cost <= 0 then return end

    local arrow_gauge = handling:call("get_ArrowGauge")
    if not arrow_gauge or not sdk.is_managed_object(arrow_gauge) then return end
    local cur_gauge = arrow_gauge:call("get_Value")
    if type(cur_gauge) ~= "number" then return end

    local max_cap          = target_param.set_num
    local target_unit_cost = target_param.unit_cost
    local cur_type         = handling:call("get_BottleType") or 0
    local cur_num          = handling:call("get_BottleNum") or 0
    local is_switch        = (cur_type ~= 0 and cur_num > 0 and cur_type ~= sel_type)
    local base_num

    if is_switch then
        -- Vanilla switch credit: carry over remaining coating energy into new coating
        local cur_param = params[cur_type]
        local cur_unit_cost = (cur_param and cur_param.unit_cost > 0) and cur_param.unit_cost or target_unit_cost
        base_num = math.min(max_cap, math.floor((cur_num * cur_unit_cost + EPSILON) / target_unit_cost))
    else
        base_num = (cur_type == sel_type and cur_num > 0) and cur_num or 0
        if base_num > 0 and base_num > cfg.trigger_threshold then return end
    end

    local needed     = math.min(cfg.refill_amount, math.max(0, max_cap - base_num))
    local affordable = math.floor((cur_gauge + EPSILON) / target_unit_cost)
    if cfg.insufficient_mode == MODE_SKIP and affordable < needed then return end

    local actual_add = math.min(needed, affordable)
    if not is_switch and actual_add <= 0 then return end

    local actual_cost = actual_add * target_unit_cost
    if actual_cost > 0.0 then
        arrow_gauge:call("sub(System.Single, System.Boolean)", actual_cost, false)
        local after_gauge = arrow_gauge:call("get_Value")
        if type(after_gauge) == "number" and math.abs(after_gauge - cur_gauge) < 1e-3 then
            arrow_gauge:set_field("_Value", math.max(0.0, cur_gauge - actual_cost))
        end
    end

    local new_num = base_num + actual_add
    handling:call("set_BottleType(app.Wp11Def.BOTTLE_TYPE)", sel_type)
    handling:call("set_BottleNum(System.Int32)", new_num)
    handling:call("set_BottleShotCount(System.Int32)", math.max(0, max_cap - new_num))
    handling:set_field("_WaitRemoveBottle", false)

    last_trigger_at = now
end

-- ============================================================================
-- Hooks
-- ============================================================================

local wp11_td = sdk.find_type_definition("app.cHunterWp11Handling")
local mikiri_method = wp11_td and wp11_td:get_method("doMikiriSuccess(System.Boolean, System.Boolean)")

if mikiri_method then
    sdk.hook(mikiri_method,
        function(args)
            if not cfg.enabled then return end
            local hunter, my_handling = get_local_bow_context()
            if not my_handling or not is_valid_combat_bow(hunter) then return end
            if sdk.to_int64(args[2]) ~= my_handling:get_address() then return end
            thread.get_hook_storage()[STORAGE_KEY] = my_handling
        end,
        function(retval)
            local storage = thread.get_hook_storage()
            local handling = storage[STORAGE_KEY]
            if handling then
                storage[STORAGE_KEY] = nil
                pcall(perform_auto_reload, handling)
            end
            return retval
        end
    )
end

for _, quest_cls in ipairs({ "app.cQuestPlaying", "app.cQuestResult" }) do
    local qtd = sdk.find_type_definition(quest_cls)
    local m_enter = qtd and qtd:get_method("enter")
    if m_enter then
        sdk.hook(m_enter, function() last_trigger_at = 0.0 end, nil)
    end
end

-- ============================================================================
-- Settings UI
-- ============================================================================

local MODE_LABELS = {
    "按现有能量尽量补（默认）",
    "能量不足目标补瓶数时跳过",
}

local function current_max_cap()
    local params = read_bottle_params()
    local max_cap = 10
    for _, p in pairs(params) do
        if p.set_num > max_cap then max_cap = p.set_num end
    end
    return max_cap
end

re.on_draw_ui(function()
    if not imgui.tree_node("弓箭看破回避自动补瓶 (Bow Mikiri Auto Reload)") then return end

    local changed = false
    local c, v
    local ui_max = current_max_cap()

    c, v = imgui.checkbox("启用 Mod", cfg.enabled)
    if c then cfg.enabled = v; changed = true end

    c, v = imgui.slider_int("同瓶触发阈值（剩余 <= N 发）", cfg.trigger_threshold, 0, ui_max)
    if c then cfg.trigger_threshold = v; changed = true end

    c, v = imgui.slider_int("单次目标补瓶数量", cfg.refill_amount, 1, ui_max)
    if c then cfg.refill_amount = v; changed = true end

    c, v = imgui.combo("能量不足目标数时", cfg.insufficient_mode + 1, MODE_LABELS)
    if c then cfg.insufficient_mode = v - 1; changed = true end

    if imgui.button("恢复默认") then
        reset_defaults()
        changed = true
    end

    if changed then save_config() end

    imgui.tree_pop()
end)
