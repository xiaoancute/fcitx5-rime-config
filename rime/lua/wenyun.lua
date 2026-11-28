--[[
问云 rime-wenyun —— Rime 按需云输入插件
https://github.com/GengXinyuan/rime-wenyun

功能：
  1. 输入状态下按触发键（默认 Control+Alt+slash，即 Ctrl+Alt+/）"问一下云端"，云候选插入候选列表前部。
  2. 双拼/辅助码适配：不直接发送原始输入码，而是取主翻译器（script_translator）
     首个整段候选的 spelling_hints 注释（词典带调全拼），归一化后作为云查询串，
     因此任意双拼方案 + 辅助码都天然兼容；全拼方案则直接使用原始码兜底。
  3. 云源：搜狗（默认，中文人名/新词质量最佳）/ 谷歌 Input Tools / 百度 olime
     （百度接口 2026-06 实测已失效，保留代码备其复活），主源失败自动回退其余源。
  4. 云候选上屏后自动记入本地 LevelDb，之后相同编码无需联网直接命中（注释 ☁）。

挂载（在输入方案的 custom 文件中 patch）：
  engine/processors/@next: lua_processor@*wenyun*processor
  engine/translators/@next: lua_translator@*wenyun*translator
  engine/filters/@next: lua_filter@*wenyun*filter

前置条件：
  - librime-lua（小狼毫/鼠须管内置；Linux 见发行版 librime-plugin-lua 等包）
  - curl 可执行（Linux/macOS 自带，Windows 10+ 自带）
  - 双拼方案需开启 translator/spelling_hints（任意 >0 的值；万象系方案默认已开）

可选配置（schema 或 custom 文件根节点）：
  wenyun:
    trigger_key: "Control+Alt+slash"
    provider: sogou        # sogou | google | baidu
    candidate_count: 5
    timeout: 1.0           # 单云源 curl 超时（秒），阻塞上限 = 超时 × 尝试源数
    db_name: "lua/wenyun"  # 云词记忆数据库路径（相对用户目录）
    debug: false           # true 时各环节状态追加写入 /tmp/wenyun.log
]]

local json = require("wenyun/json")

local M = {}

local TRIGGER_PROP = "wenyun_trigger"

-- ===== 调试 =====

local debug_enabled = false

local function dbg(msg)
    if not debug_enabled then return end
    local f = io.open("/tmp/wenyun.log", "a")
    if f then
        f:write(os.date("%H:%M:%S "), msg, "\n")
        f:close()
    end
end

-- ===== 配置 =====

local function load_config(env)
    local config = env.engine.schema.config
    local timeout = tonumber(config:get_string("wenyun/timeout") or "") or 1.0
    debug_enabled = config:get_bool("wenyun/debug") or false
    return {
        trigger_key = config:get_string("wenyun/trigger_key") or "Control+Alt+slash",
        provider = config:get_string("wenyun/provider") or "sogou",
        count = tonumber(config:get_string("wenyun/candidate_count") or "") or 5,
        timeout = timeout,
        db_name = config:get_string("wenyun/db_name") or "lua/wenyun",
        -- 自动触发：本地候选稀少时自动问云（无需按键）
        auto = config:get_bool("wenyun/auto") or false,
        auto_min_len = tonumber(config:get_string("wenyun/auto_min_len") or "") or 4,
        auto_max_cands = tonumber(config:get_string("wenyun/auto_max_cands") or "") or 3,
        auto_interval = tonumber(config:get_string("wenyun/auto_interval") or "") or 1.0,
    }
end

-- ===== 云词记忆数据库（librime-lua 标准 UserDb/LevelDb） =====

-- 进程内复用同一 db 实例，避免重复 open 抢锁
local db_pool = {}

local function open_db(name)
    local db = db_pool[name]
    if not db then
        db = UserDb and UserDb(name, "userdb") or LevelDb(name)
        db_pool[name] = db
    end
    if not db:loaded() then
        db:open()
    end
    return db
end

-- ===== 带调全拼 → 无调查询串 =====

local tone_map = {
    ['ā']='a', ['á']='a', ['ǎ']='a', ['à']='a',
    ['ē']='e', ['é']='e', ['ě']='e', ['è']='e',
    ['ī']='i', ['í']='i', ['ǐ']='i', ['ì']='i',
    ['ō']='o', ['ó']='o', ['ǒ']='o', ['ò']='o',
    ['ū']='u', ['ú']='u', ['ǔ']='u', ['ù']='u',
    ['ǖ']='v', ['ǘ']='v', ['ǚ']='v', ['ǜ']='v', ['ü']='v',
    ['ń']='n', ['ň']='n', ['ǹ']='n',
}

local function remove_tone(s)
    local out = {}
    for uchar in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        out[#out + 1] = tone_map[uchar] or uchar
    end
    local r = table.concat(out):lower():gsub("[^a-z]", "")
    return r
end

-- spelling_hints 注释 → 无调全拼串。
-- 兼容两类格式：纯带调拼音 "yáng lè kùn"；
-- 万象系 "带调拼音;辅码,辅码" 如 "yǎng;ya,yd le;aa,vu kùn;km"（取 ; 前部分）。
local function comment_to_pinyin(comment)
    local syls = {}
    for chunk in comment:gmatch("%S+") do
        local py = remove_tone(chunk:match("^([^;]+)") or "")
        if #py > 0 then syls[#syls + 1] = py end
    end
    return table.concat(syls)
end

-- ===== HTTP（阻塞，仅在主动触发时调用，受 curl 超时约束） =====

local function http_get(url, timeout)
    local cmd = string.format('curl -sm %.1f --compressed "%s" 2>/dev/null', timeout, url)
    local f = io.popen(cmd, "r")
    if not f then dbg("http: popen failed") return nil end
    local body = f:read("*a")
    f:close()
    dbg("http: " .. url:sub(1, 60) .. " -> " .. tostring(body and #body) .. " bytes")
    if body and #body > 0 then return body end
    return nil
end

-- ===== 云源，统一返回 { {text=词, pinyin=注音}, ... }，仅保留覆盖全部编码的候选 =====

-- 搜狗云：二进制私有协议，响应 UTF-16LE。
-- 协议参考 librime-cloud 的 sougou.lua（算法溯源
-- https://github.com/wanghuafeng/common_utils rong_tools/sogou_cloud_words.py），
-- 本文件为独立重新实现。

local function utf16le_to_utf8(s)
    local out = {}
    local i = 1
    while i + 1 <= #s do
        local code = s:byte(i) + s:byte(i + 1) * 256
        i = i + 2
        if code >= 0xD800 and code <= 0xDBFF and i + 1 <= #s then
            local lo = s:byte(i) + s:byte(i + 1) * 256
            if lo >= 0xDC00 and lo <= 0xDFFF then
                code = 0x10000 + (code - 0xD800) * 0x400 + (lo - 0xDC00)
                i = i + 2
            end
        end
        out[#out + 1] = utf8.char(code)
    end
    return table.concat(out)
end

-- 载荷 = len .. token .. keylen .. pinyin .. xor 校验，经 printf 八进制转义喂给 curl
local function sogou_payload_printf(pinyin)
    local token = "\0\5\0\0\0\0\1"
    local data = string.char(#token + #pinyin + 3) .. token .. string.char(#pinyin) .. pinyin
    local xor = 0
    local esc = {}
    for j = 1, #data do
        local b = data:byte(j)
        xor = xor ~ b
        esc[#esc + 1] = string.format("\\%03o", b)
    end
    esc[#esc + 1] = string.format("\\%03o", xor)
    return table.concat(esc)
end

local function fetch_sogou(pinyin, count, timeout)
    local url = "http://shouji.sogou.com/web_ime/mobile.php" ..
        "?durtot=0&h=000000000000000&r=store_mf_wandoujia&v=3.7"
    local cmd = string.format("printf '%s' | curl -sm %.1f --data-binary @- \"%s\" 2>/dev/null",
        sogou_payload_printf(pinyin), timeout, url)
    local f = io.popen(cmd, "r")
    if not f then return nil end
    local r = f:read("*a")
    f:close()
    dbg("sogou: " .. tostring(r and #r) .. " bytes")
    if not r or #r < 0x16 then return nil end
    local num = r:byte(0x13) + r:byte(0x14) * 256
    if num == 0 or num > 32 then return nil end
    local out = {}
    local pos = 0x14  -- 0-based 偏移，lua 取串时 +1
    local ok = pcall(function()
        for _ = 1, num do
            local slen = r:byte(pos + 1) + r:byte(pos + 2) * 256
            pos = pos + 2
            local word = utf16le_to_utf8(r:sub(pos + 1, pos + slen))
            pos = pos + slen
            slen = r:byte(pos + 1) + r:byte(pos + 2) * 256
            pos = pos + slen + 2
            slen = r:byte(pos + 1) + r:byte(pos + 2) * 256
            pos = pos + slen + 2 + 1
            if #word > 0 and #out < count then
                out[#out + 1] = { text = word, pinyin = pinyin }
            end
        end
    end)
    if not ok or #out == 0 then return nil end
    return out
end

local function fetch_google(pinyin, count, timeout)
    local url = "https://inputtools.google.com/request?text=" .. pinyin ..
        "&itc=zh-t-i0-pinyin&num=" .. count .. "&cp=0&cs=1&ie=utf-8&oe=utf-8"
    local body = http_get(url, timeout)
    if not body then return nil end
    local ok, j = pcall(json.decode, body)
    if not ok or type(j) ~= "table" or j[1] ~= "SUCCESS" then return nil end
    local block = j[2] and j[2][1]
    if not block then return nil end
    local words = block[2] or {}
    local meta = block[4] or {}
    local ml = meta.matched_length
    local ann = meta.annotation or {}
    local out = {}
    for i, w in ipairs(words) do
        local matched = ml and ml[i] or #pinyin
        if matched == #pinyin then
            out[#out + 1] = { text = w, pinyin = ann[i] or pinyin }
        end
    end
    if #out > 0 then return out end
    return nil
end

local function fetch_baidu(pinyin, count, timeout)
    local url = "https://olime.baidu.com/py?input=" .. pinyin ..
        "&inputtype=py&bg=0&ed=" .. count ..
        "&result=hanzi&resultcoding=utf-8&ch_en=0&clientinfo=web&version=1"
    local body = http_get(url, timeout)
    if not body then return nil end
    local ok, j = pcall(json.decode, body)
    if not ok or type(j) ~= "table" or j.status ~= "T" then return nil end
    local items = j.result and j.result[1]
    if not items then return nil end
    local out = {}
    for _, v in ipairs(items) do
        -- v = { 词, 匹配编码长度, { pinyin = "yang'le'kun" } }
        if v[2] == #pinyin then
            local py = (v[3] and v[3].pinyin or pinyin):gsub("'", " ")
            out[#out + 1] = { text = v[1], pinyin = py }
        end
    end
    if #out > 0 then return out end
    return nil
end

local providers = {
    sogou = { fetch = fetch_sogou, label = "搜狗云" },
    google = { fetch = fetch_google, label = "谷歌云" },
    baidu = { fetch = fetch_baidu, label = "百度云" },
}

-- translator 写入、filter 读取（同一 lua VM 内共享）
local last_label = nil

local function cloud_query(pinyin, cfg)
    local order = { cfg.provider }
    for _, name in ipairs({ "sogou", "google", "baidu" }) do
        if name ~= cfg.provider then order[#order + 1] = name end
    end
    for _, name in ipairs(order) do
        local p = providers[name]
        if p then
            local results = p.fetch(pinyin, cfg.count, cfg.timeout)
            if results then return results, p.label end
        end
    end
    return nil
end

-- ===== 取整段无调全拼：主翻译器首个整段候选的 spelling_hints 注释 =====

local function get_full_pinyin(input, seg, env)
    if not env.main_translator and Component and Component.Translator then
        pcall(function()
            env.main_translator = Component.Translator(env.engine, "translator", "script_translator")
        end)
    end
    if env.main_translator then
        local ok, translation = pcall(function()
            return env.main_translator:query(input, seg)
        end)
        if ok and translation then
            local seen, full, found = 0, 0, nil
            for cand in translation:iter() do
                seen = seen + 1
                if cand._end - cand.start >= seg._end - seg.start then
                    full = full + 1
                    if not found then
                        local py = comment_to_pinyin(cand.comment or "")
                        if #py > 0 then found = py end
                    end
                end
                if seen >= 8 then break end
            end
            if found then return found, full end
        end
    end
    -- 兜底：全拼方案下原始码即查询串
    if input:match("^[a-z]+$") then return input, 0 end
    return nil, 0
end

-- ===== processor：触发键 =====

local function proc_init(env)
    env.wenyun_cfg = load_config(env)
end

local function proc_func(key, env)
    local kAccepted, kNoop = 1, 2
    local ctx = env.engine.context
    if key:repr() == env.wenyun_cfg.trigger_key and ctx:is_composing() then
        dbg("processor: trigger key, input=" .. ctx.input)
        ctx:set_property(TRIGGER_PROP, "1")
        ctx:refresh_non_confirmed_composition()
        return kAccepted
    end
    return kNoop
end

M.processor = { init = proc_init, func = proc_func }

-- ===== translator：云词记忆 + 触发式云查询 =====

local function trans_init(env)
    env.wenyun_cfg = load_config(env)
    env.auto_done = {}
    env.auto_last = 0
    local ok = pcall(function()
        env.db = open_db(env.wenyun_cfg.db_name)
    end)
    if not ok then env.db = nil end

    local ctx = env.engine.context
    env.commit_conn = ctx.commit_notifier:connect(function(c)
        local pend = env.pending
        env.pending = nil
        if not pend or not env.db then return end
        local text = c:get_commit_text()
        if not pend.words[text] then return end
        local key = pend.input .. "\t" .. text
        local cnt = tonumber((env.db:fetch(key) or ""):match("^(%d+)")) or 0
        env.db:update(key, tostring(cnt + 1))
    end)
end

local function trans_fini(env)
    if env.commit_conn then
        env.commit_conn:disconnect()
        env.commit_conn = nil
    end
    env.db = nil
end

-- os.time 在部分 librime-lua 构建里不可用；拿不到就退回不做时间节流
local function now_ts()
    local ok, t = pcall(function() return os.time() end)
    if ok and type(t) == "number" then return t end
    return 0
end

local function trans_func(input, seg, env)
    local ctx = env.engine.context

    -- A) 云词记忆：相同编码直接命中（纯本地查询，不联网）
    if env.db and input:match("^[a-zA-Z0-9]+$") then
        local prefix = input .. "\t"
        local hits = {}
        local da = env.db:query(prefix)
        if da then
            for key, value in da:iter() do
                local word = key:sub(#prefix + 1)
                if word ~= "" and not word:find("\t", 1, true) then
                    hits[#hits + 1] = { text = word, cnt = tonumber(value) or 0 }
                end
            end
        end
        table.sort(hits, function(a, b) return a.cnt > b.cnt end)
        for _, h in ipairs(hits) do
            local c = Candidate("wenyun_hist", seg.start, seg._end, h.text, "☁")
            c.quality = 5000
            yield(c)
        end
    end

    -- B) 云查询：手动触发键，或本地候选稀少时自动触发
    local manual = ctx:get_property(TRIGGER_PROP) == "1"
    if manual then
        ctx:set_property(TRIGGER_PROP, "")
        dbg("translator: triggered, input=" .. input)
    elseif not env.wenyun_cfg.auto then
        return
    end

    if not input:match("^[a-zA-Z0-9]+$") then return end

    local pinyin, full_count
    if manual then
        pinyin = get_full_pinyin(input, seg, env)
    else
        dbg("auto: input=" .. input .. " len=" .. #input)
        if #input < env.wenyun_cfg.auto_min_len then dbg("auto: skip 长度不足") return end
        if env.auto_done[input] then dbg("auto: skip 已问过") return end
        local now = now_ts()
        if now ~= 0 and now - (env.auto_last or 0) < env.wenyun_cfg.auto_interval then dbg("auto: skip 节流") return end
        env.auto_done[input] = true
        env.auto_last = now
        pinyin, full_count = get_full_pinyin(input, seg, env)
        dbg("auto: pinyin=" .. tostring(pinyin) .. " full=" .. tostring(full_count))
        if not pinyin then dbg("auto: skip 取不到全拼") return end
        if (full_count or 0) >= env.wenyun_cfg.auto_max_cands then dbg("auto: skip 本地候选足够") return end
        dbg("translator: auto query, local_cands=" .. tostring(full_count))
    end
    dbg("translator: pinyin=" .. tostring(pinyin))
    if not pinyin or #pinyin == 0 then return end

    local results, label = cloud_query(pinyin, env.wenyun_cfg)
    dbg("translator: provider=" .. tostring(label) .. " results=" .. tostring(results and #results))
    if not results then return end

    env.pending = { input = input, words = {} }
    last_label = label
    for _, r in ipairs(results) do
        env.pending.words[r.text] = r.pinyin
        local c = Candidate("wenyun", seg.start, seg._end, r.text, "(" .. label .. ")")
        c.quality = 10000
        yield(c)
    end
end

M.translator = { init = trans_init, func = trans_func, fini = trans_fini }

-- ===== filter：恢复云候选注释 =====
-- 万象系的 super_comment 会清空它不认识的候选注释，本 filter 挂在过滤器链末尾
-- 按候选 type 补回标记；对其他方案无副作用。

local function filter_func(input, env)
    -- wenyun/label 为空字符串时不显示任何来源标记
    local label = env.engine.schema.config:get_string("wenyun/label") or ""
    for cand in input:iter() do
        local g = cand:get_genuine()
        if g.type == "wenyun" then
            g.comment = (label ~= "") and (" (" .. label .. ")") or ""
        elseif g.type == "wenyun_hist" then
            g.comment = (label ~= "") and " ☁" or ""
        end
        yield(cand)
    end
end

M.filter = filter_func

return M
