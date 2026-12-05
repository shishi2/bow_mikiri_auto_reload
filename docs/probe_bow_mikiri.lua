-- probe_bow_mikiri.lua
-- Read-only TDB metadata & Mikiri / Bottle / ArrowGauge timeline probe for MHWilds Bow (Wp11).
-- Safe: NEVER invokes unknown methods and NEVER mutates game state.
-- Output:
--   1. <GameRoot>/re2_framework_log.txt  (prefix: [BowProbe])
--   2. <GameRoot>/reframework/data/probe_bow_mikiri_report.json

local TAG = "[BowProbe]"
local REPORT_PATH = "probe_bow_mikiri_report.json"
local BOW = 11

local id_td = sdk.find_type_definition("ace.ACTION_ID")

local PRIMITIVE_TYPES = {
    ["System.Single"] = true,
    ["System.Double"] = true,
    ["System.Int32"] = true,
    ["System.UInt32"] = true,
    ["System.Int16"] = true,
    ["System.UInt16"] = true,
    ["System.Byte"] = true,
    ["System.SByte"] = true,
    ["System.Int64"] = true,
    ["System.UInt64"] = true,
    ["System.Boolean"] = true,
}

local SUBOBJ_KEYWORDS = {
    "gauge", "arrow", "bottle", "coat", "mikiri", "dodge",
    "reload", "select", "equip", "trick", "sound", "se", "efx", "effect",
}

local SKIP_TYPE_PATTERNS = {
    "Transform", "Motion", "Collider", "Physics", "Camera",
    "Mesh", "Gui", "GUI", "Input", "PosHistory", "SightController",
    "Joint", "Material", "Render", "Behavior",
}

local state = {
    meta_dumped = false,
    frame = 0,
    last_base = "",
    last_sub = "",
    last_base_cls = "",
    last_sub_cls = "",
    last_discrete = {},    -- path -> tostring(val)
    last_floats = {},      -- path -> number
    dumped_actions = {},   -- action class full name -> true
    trace_frames_left = 0,
    trace_reason = "",
    trace_index = 0,
    status = "Waiting for MasterPlayer holding Bow (WeaponType == 11)...",
    report = {
        meta = {},
        bottle_params = {},
        dumped_actions = {},
        discrete_changes = {},
        float_jumps = {},
        timelines = {},
        manual_snapshots = {},
    },
}

local function log_info(msg)
    log.info(TAG .. " " .. tostring(msg))
end

local function matches_any(str, keywords)
    if not str then return false end
    local low = string.lower(str)
    for _, kw in ipairs(keywords) do
        if string.find(low, kw, 1, true) then return true end
    end
    return false
end

local function should_skip_type(tname)
    if not tname then return true end
    for _, pat in ipairs(SKIP_TYPE_PATTERNS) do
        if string.find(tname, pat, 1, true) then return true end
    end
    return false
end

local function is_enum_type(td)
    if not td then return false end
    local ok, parent = pcall(function() return td:get_parent_type() end)
    if not ok or not parent then return false end
    local ok2, pname = pcall(function() return parent:get_full_name() end)
    return ok2 and pname == "System.Enum"
end

local function get_local_bow()
    local ok, hunter = pcall(function()
        local pm = sdk.get_managed_singleton("app.PlayerManager")
        local mp = pm and pm:getMasterPlayer()
        return mp and mp:get_Character()
    end)
    if not ok or not hunter then return nil end
    local ok_m, is_master = pcall(function() return hunter:get_IsMaster() end)
    local ok_u, is_user = pcall(function() return hunter:get_IsUserControl() end)
    local ok_w, wtype = pcall(function() return hunter:get_WeaponType() end)
    if ok_m and is_master and ok_u and is_user and ok_w and wtype == BOW then
        return hunter
    end
    return nil
end

local function read_action_info(ctrl)
    if not ctrl or not id_td then return "nil", "nil" end
    local key = "nil"
    local cls = "nil"
    pcall(function()
        local aid = ctrl:call("get_CurrentActionID")
        if aid then
            local cat = sdk.get_native_field(aid, id_td, "_Category")
            local idx = sdk.get_native_field(aid, id_td, "_Index")
            key = tostring(cat) .. "/" .. tostring(idx)
        end
    end)
    pcall(function()
        local act = ctrl:call("get_CurrentAction")
        if act then
            local td = act:get_type_definition()
            if td then cls = td:get_full_name() or td:get_name() or "unknown" end
        end
    end)
    return key, cls
end

local function dump_type_def(td, filter_kws, walk_parents)
    if not td then return nil end
    local result = { type_chain = {}, fields = {}, methods = {} }
    local seen_f = {}
    local seen_m = {}
    local cur = td
    local depth = 0
    local max_depth = walk_parents and 6 or 1

    while cur and depth < max_depth do
        depth = depth + 1
        local tname = ""
        pcall(function() tname = cur:get_full_name() or cur:get_name() or "" end)
        if tname == "" or tname == "System.Object" or tname == "via.clr.ManagedObject" then
            break
        end
        result.type_chain[#result.type_chain + 1] = tname

        local fields = nil
        pcall(function() fields = cur:get_fields() end)
        for _, f in ipairs(fields or {}) do
            local ok_s, is_static = pcall(function() return f:is_static() end)
            if ok_s and not is_static then
                local fn = f:get_name() or "?"
                local ft = f:get_type() and f:get_type():get_full_name() or "?"
                local key = fn .. ":" .. ft
                if not seen_f[key] and (not filter_kws or matches_any(fn .. " " .. ft, filter_kws)) then
                    seen_f[key] = true
                    result.fields[#result.fields + 1] = {
                        owner = tname,
                        name = fn,
                        type = ft,
                    }
                end
            end
        end

        local methods = nil
        pcall(function() methods = cur:get_methods() end)
        for _, m in ipairs(methods or {}) do
            local mn = m:get_name() or "?"
            local pnames = {}
            local pts = nil
            pcall(function() pts = m:get_param_types() end)
            for _, pt in ipairs(pts or {}) do
                pnames[#pnames + 1] = pt:get_full_name() or "?"
            end
            local rt = m:get_return_type() and m:get_return_type():get_full_name() or "?"
            local sig = mn .. "(" .. table.concat(pnames, ", ") .. ") -> " .. rt
            if not seen_m[sig] and (not filter_kws or matches_any(sig, filter_kws)) then
                seen_m[sig] = true
                result.methods[#result.methods + 1] = {
                    owner = tname,
                    signature = sig,
                }
            end
        end

        local next_td = nil
        pcall(function() next_td = cur:get_parent_type() end)
        cur = next_td
    end

    return result
end

local function log_type_dump(label, dump_data)
    if not dump_data then return end
    log_info("=== META: " .. label .. " [" .. table.concat(dump_data.type_chain, " -> ") .. "] ===")
    for _, f in ipairs(dump_data.fields) do
        log_info(string.format("  F [%s] %s : %s", f.owner, f.name, f.type))
    end
    for _, m in ipairs(dump_data.methods) do
        log_info(string.format("  M [%s] %s", m.owner, m.signature))
    end
end

-- Pure get_field snapshot of primitive & enum fields on an object (up to depth 2 on relevant sub-objects)
local function snapshot_object(obj, prefix, depth, out)
    if not obj or depth > 2 then return end
    local ok_m, is_managed = pcall(function() return sdk.is_managed_object(obj) end)
    if not ok_m or not is_managed then return end

    local td = nil
    pcall(function() td = obj:get_type_definition() end)
    if not td then return end

    local cur = td
    local guard = 0
    local visited_fields = {}

    while cur and guard < 5 do
        guard = guard + 1
        local tname = ""
        pcall(function() tname = cur:get_full_name() or "" end)
        if tname == "" or tname == "System.Object" or tname == "via.clr.ManagedObject" then
            break
        end
        if should_skip_type(tname) then break end

        local fields = nil
        pcall(function() fields = cur:get_fields() end)
        for _, f in ipairs(fields or {}) do
            local ok_s, is_static = pcall(function() return f:is_static() end)
            if ok_s and not is_static then
                local fn = f:get_name() or ""
                if fn ~= "" and not visited_fields[fn] then
                    visited_fields[fn] = true
                    local ftd = f:get_type()
                    local ft = ftd and ftd:get_full_name() or ""
                    local fpath = prefix .. "." .. fn
                    if PRIMITIVE_TYPES[ft] or is_enum_type(ftd) then
                        local ok_v, val = pcall(function() return obj:get_field(fn) end)
                        if ok_v and val ~= nil then
                            out[fpath] = {
                                val = val,
                                type = ft,
                                is_float = (ft == "System.Single" or ft == "System.Double"),
                            }
                        end
                    elseif depth < 2 and not should_skip_type(ft) and matches_any(fn .. " " .. ft, SUBOBJ_KEYWORDS) then
                        local ok_sub, sub = pcall(function() return obj:get_field(fn) end)
                        if ok_sub and sub ~= nil then
                            snapshot_object(sub, fpath, depth + 1, out)
                        end
                    end
                end
            end
        end

        local next_td = nil
        pcall(function() next_td = cur:get_parent_type() end)
        cur = next_td
    end
end

local function flatten_snapshot(snap)
    local flat = {}
    for k, rec in pairs(snap) do
        if type(rec.val) == "number" or type(rec.val) == "boolean" or type(rec.val) == "string" then
            flat[k] = rec.val
        else
            flat[k] = tostring(rec.val)
        end
    end
    return flat
end

local function save_report()
    local ok, err = pcall(json.dump_file, REPORT_PATH, state.report)
    if ok then
        log_info("Saved report to reframework/data/" .. REPORT_PATH)
        state.status = "Saved report to reframework/data/" .. REPORT_PATH
    else
        log_info("Failed saving report: " .. tostring(err))
    end
end

local function dump_bottle_params()
    state.report.bottle_params = {}
    local ok, err = pcall(function()
        local pm = sdk.get_managed_singleton("app.PlayerManager")
        local catalog = pm and pm:get_Catalog()
        local param = catalog and catalog:getWeaponActionParam(BOW)
        if not param then
            log_info("Wp11ActionParam not ready yet.")
            return
        end

        local param_td = param:get_type_definition()
        local param_dump = dump_type_def(param_td, SUBOBJ_KEYWORDS, true)
        state.report.meta["Wp11ActionParam"] = param_dump
        log_type_dump("Wp11ActionParam (filtered)", param_dump)

        local bdata = param:get_field("_BottleParamData")
        local dict = bdata and bdata:get_field("_ParamDict")
        local entries = dict and dict:get_field("_entries")
        local count = dict and dict:get_field("_count") or 0
        log_info("=== BottleParamData entries: " .. tostring(count) .. " ===")

        local dumped_bparam_td = false
        for i = 0, count - 1 do
            local entry = entries[i]
            local value = entry and entry:get_field("value")
            if value then
                if not dumped_bparam_td then
                    dumped_bparam_td = true
                    local btd = value:get_type_definition()
                    local bdump = dump_type_def(btd, nil, true)
                    state.report.meta["cBottleParam"] = bdump
                    log_type_dump("cBottleParam (full)", bdump)
                end
                local snap = {}
                snapshot_object(value, "bottle", 1, snap)
                local flat = flatten_snapshot(snap)
                state.report.bottle_params[#state.report.bottle_params + 1] = flat
                local parts = {}
                for k, v in pairs(flat) do
                    parts[#parts + 1] = k:gsub("^bottle%.", "") .. "=" .. tostring(v)
                end
                table.sort(parts)
                log_info("  [" .. i .. "] " .. table.concat(parts, ", "))
            end
        end
    end)
    if not ok then
        log_info("dump_bottle_params error: " .. tostring(err))
    end
end

local function dump_initial_metadata(hunter)
    local ok, err = pcall(function()
        local handling = hunter:get_WeaponHandling()
        if not handling then
            log_info("get_WeaponHandling() is nil")
            return
        end

        -- 1. Full metadata of app.cHunterWp11Handling (and parent chain)
        local htd = handling:get_type_definition()
        local hdump = dump_type_def(htd, nil, true)
        state.report.meta["WeaponHandling"] = hdump
        log_type_dump("WeaponHandling (full)", hdump)

        -- 2. Inspect any interesting sub-objects directly on handling
        local cur = htd
        local guard = 0
        while cur and guard < 4 do
            guard = guard + 1
            local tname = cur:get_full_name() or ""
            if tname == "" or tname == "System.Object" then break end
            for _, f in ipairs(cur:get_fields() or {}) do
                if not f:is_static() then
                    local fn = f:get_name() or ""
                    local ftd = f:get_type()
                    local ft = ftd and ftd:get_full_name() or ""
                    if not PRIMITIVE_TYPES[ft] and not is_enum_type(ftd)
                        and not should_skip_type(ft) and matches_any(fn .. " " .. ft, SUBOBJ_KEYWORDS) then
                        local ok_sub, sub = pcall(function() return handling:get_field(fn) end)
                        if ok_sub and sub and sdk.is_managed_object(sub) then
                            local sub_td = sub:get_type_definition()
                            local sub_key = "SubObj:" .. fn .. "(" .. (sub_td and sub_td:get_full_name() or ft) .. ")"
                            if not state.report.meta[sub_key] then
                                local sdump = dump_type_def(sub_td, nil, true)
                                state.report.meta[sub_key] = sdump
                                log_type_dump(sub_key, sdump)
                            end
                        end
                    end
                end
            end
            cur = cur:get_parent_type()
        end

        -- 3. Filtered metadata on HunterCharacter for mikiri / dodge / bottle / sound / effect
        local hchar_td = sdk.find_type_definition("app.HunterCharacter")
        local hc_dump = dump_type_def(hchar_td, SUBOBJ_KEYWORDS, false)
        state.report.meta["HunterCharacter_filtered"] = hc_dump
        log_type_dump("HunterCharacter (filtered)", hc_dump)

        -- 4. Bottle params
        dump_bottle_params()

        -- 5. Initial live snapshot of handling
        local snap = {}
        snapshot_object(handling, "wh", 0, snap)
        state.report.manual_snapshots["initial_draw"] = flatten_snapshot(snap)
        log_info("=== Initial WeaponHandling Live Snapshot ===")
        local keys = {}
        for k in pairs(snap) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, k in ipairs(keys) do
            local rec = snap[k]
            log_info(string.format("  %s (%s) = %s", k, rec.type, tostring(rec.val)))
            if rec.is_float and type(rec.val) == "number" then
                state.last_floats[k] = rec.val
            else
                state.last_discrete[k] = tostring(rec.val)
            end
        end

        state.meta_dumped = true
        state.status = "Metadata dumped! Switch coatings, manual reload once, and perform 1 Discerning Dodge."
        save_report()
    end)
    if not ok then
        log_info("dump_initial_metadata error: " .. tostring(err))
    end
end

local function dump_action_class_once(ctrl, label)
    if not ctrl then return end
    pcall(function()
        local act = ctrl:call("get_CurrentAction")
        if not act or not sdk.is_managed_object(act) then return end
        local td = act:get_type_definition()
        local fname = td and td:get_full_name() or ""
        if fname == "" or state.dumped_actions[fname] then return end
        state.dumped_actions[fname] = true
        local adump = dump_type_def(td, nil, true)
        state.report.dumped_actions[label .. ":" .. fname] = adump
        log_type_dump("Action " .. label .. " -> " .. fname, adump)
    end)
end

local function start_timeline_trace(reason, frames)
    state.trace_index = state.trace_index + 1
    state.trace_frames_left = frames
    state.trace_reason = reason
    local entry = {
        id = state.trace_index,
        reason = reason,
        start_time = os.clock(),
        samples = {},
    }
    state.report.timelines[#state.report.timelines + 1] = entry
    log_info(string.format(">>> START TIMELINE #%d (%s) <<<", state.trace_index, reason))
end

local function take_manual_snapshot(hunter, label)
    if not hunter then return end
    pcall(function()
        local handling = hunter:get_WeaponHandling()
        if not handling then return end
        local snap = {}
        snapshot_object(handling, "wh", 0, snap)
        local flat = flatten_snapshot(snap)
        state.report.manual_snapshots[label] = flat
        log_info("=== Manual Snapshot: " .. label .. " ===")
        local keys = {}
        for k in pairs(flat) do keys[#keys + 1] = k end
        table.sort(keys)
        for _, k in ipairs(keys) do
            log_info("  " .. k .. " = " .. tostring(flat[k]))
        end
        save_report()
    end)
end

re.on_frame(function()
    state.frame = state.frame + 1
    local hunter = get_local_bow()
    if not hunter then return end

    if not state.meta_dumped then
        dump_initial_metadata(hunter)
        return
    end

    local ok_wh, handling = pcall(function() return hunter:get_WeaponHandling() end)
    if not ok_wh or not handling then return end

    local base_ctrl, sub_ctrl = nil, nil
    pcall(function() base_ctrl = hunter:call("get_BaseActionController") end)
    pcall(function() sub_ctrl = hunter:call("get_SubActionController") end)

    local base_key, base_cls = read_action_info(base_ctrl)
    local sub_key, sub_cls = read_action_info(sub_ctrl)

    -- Detect relevant action transitions
    local base_changed = (base_key ~= state.last_base)
    local sub_changed = (sub_key ~= state.last_sub)

    if base_changed or sub_changed then
        if base_key == "2/9" or base_key == "2/33" or sub_key == "1/1" or sub_key == "2/6" then
            log_info(string.format("[t=%.3f f=%d] ACTION BASE=%s(%s) | SUB=%s(%s)",
                os.clock(), state.frame, base_key, base_cls, sub_key, sub_cls))
        end

        -- Dump native Reload action (SUB 2/6) and Dodge / Mikiri action classes once
        if sub_changed and sub_key == "2/6" then
            dump_action_class_once(sub_ctrl, "SUB_2_6_Reload")
            start_timeline_trace("ManualReload_SUB_2_6", 20)
        elseif sub_changed and sub_key == "1/1" then
            dump_action_class_once(sub_ctrl, "SUB_1_1_Mikiri")
            dump_action_class_once(base_ctrl, "BASE_during_SUB_1_1")
            start_timeline_trace("Mikiri_SUB_1_1", 25)
        elseif base_changed and (base_key == "2/9" or base_key == "2/33") then
            dump_action_class_once(base_ctrl, "BASE_" .. base_key:gsub("/", "_"))
            if state.trace_frames_left <= 0 then
                start_timeline_trace("BowDodge_BASE_" .. base_key, 20)
            end
        end

        state.last_base = base_key
        state.last_sub = sub_key
        state.last_base_cls = base_cls
        state.last_sub_cls = sub_cls
    end

    -- Snapshot handling primitive/enum fields
    local snap = {}
    snapshot_object(handling, "wh", 0, snap)

    -- 1. Log any discrete (int/enum/bool) field change (e.g., switching coatings, firing, reloading)
    for k, rec in pairs(snap) do
        if not rec.is_float then
            local sval = tostring(rec.val)
            local prev = state.last_discrete[k]
            if prev ~= nil and prev ~= sval then
                local line = string.format("[t=%.3f f=%d] DISCRETE %s : %s -> %s (BASE=%s SUB=%s)",
                    os.clock(), state.frame, k, prev, sval, base_key, sub_key)
                log_info(line)
                if #state.report.discrete_changes < 200 then
                    state.report.discrete_changes[#state.report.discrete_changes + 1] = {
                        t = os.clock(),
                        frame = state.frame,
                        field = k,
                        from = prev,
                        to = sval,
                        base = base_key,
                        sub = sub_key,
                    }
                end
            end
            state.last_discrete[k] = sval
        elseif type(rec.val) == "number" then
            -- 2. Log significant single-frame float jumps (e.g., Mikiri +10/+25 or Reload -30)
            local prev = state.last_floats[k]
            if prev ~= nil then
                local delta = rec.val - prev
                if math.abs(delta) >= 2.0 and not string.find(k, "Timer", 1, true) then
                    local line = string.format("[t=%.3f f=%d] FLOAT_JUMP %s : %.3f -> %.3f (delta=%+.3f | BASE=%s SUB=%s)",
                        os.clock(), state.frame, k, prev, rec.val, delta, base_key, sub_key)
                    log_info(line)
                    if #state.report.float_jumps < 200 then
                        state.report.float_jumps[#state.report.float_jumps + 1] = {
                            t = os.clock(),
                            frame = state.frame,
                            field = k,
                            from = prev,
                            to = rec.val,
                            delta = delta,
                            base = base_key,
                            sub = sub_key,
                        }
                    end
                end
            end
            state.last_floats[k] = rec.val
        end
    end

    -- 3. Record frame-by-frame timeline during dodge / Mikiri / manual reload
    if state.trace_frames_left > 0 then
        local current_tl = state.report.timelines[#state.report.timelines]
        if current_tl then
            local compact = {}
            for k, rec in pairs(snap) do
                if matches_any(k, { "gauge", "arrow", "bottle", "mikiri", "select", "equip", "charge", "stamina" }) then
                    compact[k] = rec.val
                end
            end
            current_tl.samples[#current_tl.samples + 1] = {
                t = os.clock(),
                frame = state.frame,
                base = base_key,
                base_cls = base_cls,
                sub = sub_key,
                sub_cls = sub_cls,
                fields = compact,
            }
            local parts = {}
            for k, v in pairs(compact) do
                if type(v) == "number" then
                    parts[#parts + 1] = string.format("%s=%.2f", k:gsub("^wh%.", ""), v)
                else
                    parts[#parts + 1] = string.format("%s=%s", k:gsub("^wh%.", ""), tostring(v))
                end
            end
            table.sort(parts)
            log_info(string.format("  [TL#%d f=%d BASE=%s SUB=%s] %s",
                current_tl.id, state.frame, base_key, sub_key, table.concat(parts, " | ")))
        end
        state.trace_frames_left = state.trace_frames_left - 1
        if state.trace_frames_left == 0 then
            log_info(string.format("<<< END TIMELINE #%d >>>", state.trace_index))
            save_report()
        end
    end
end)

re.on_draw_ui(function()
    if not imgui.tree_node("Bow Mikiri Probe (Read-Only)") then return end

    imgui.text("Status: " .. state.status)
    imgui.text(string.format("BASE: %s (%s)", state.last_base, state.last_base_cls))
    imgui.text(string.format("SUB : %s (%s)", state.last_sub, state.last_sub_cls))
    imgui.text(string.format("Captured: %d discrete changes | %d float jumps | %d timelines",
        #state.report.discrete_changes, #state.report.float_jumps, #state.report.timelines))

    local hunter = get_local_bow()
    if imgui.button("Re-Dump Wp11 Metadata") and hunter then
        state.meta_dumped = false
        dump_initial_metadata(hunter)
    end
    imgui.same_line()
    if imgui.button("Save Report JSON") then
        save_report()
    end

    if hunter then
        if imgui.button("Snap: Loaded Coating") then take_manual_snapshot(hunter, "loaded_coating") end
        imgui.same_line()
        if imgui.button("Snap: Switched Selection") then take_manual_snapshot(hunter, "switched_selection") end
        imgui.same_line()
        if imgui.button("Snap: Empty / No Coating") then take_manual_snapshot(hunter, "empty_or_none") end
    end

    imgui.tree_pop()
end)
