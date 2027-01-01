-- 石头剪刀布（带状态机）：只有 AI 明确调用 rps_start 开始游戏后，插件才生效。
-- 状态机（会话隔离存储 rps.state）：
--   idle（默认，完全静默） --rps_start--> await_user --用户出拳--> await_ai
--   --rps_play(AI出拳)--> 判胜负 --> idle
--   任意对局态 --用户说结束 / rps_stop--> idle
-- 非对局状态：on_outbound 不接管、on_prompt 返回空，绝不自动触发；
-- 用户说我今天被石头绊倒了这类普通聊天不会被脱敏。
local R = require('rps')

local K_STATE = 'rps.state'         -- idle / await_user / await_ai（空串视作 idle）
local K_USER = 'rps.user'           -- 用户出的拳（规范名）
local K_INCONSISTENT = 'rps.inconsistent' -- '1' 表示矛盾文案
local TALLY_KEY = 'rps.tally'       -- 本会话累计战绩（跨对局保留，退出画布时告诉 AI）

-- ---- 文案读取（string.lua） ----
-- 工具规格描述与提示文案集中在同目录 string.lua，由宿主注入全局 strings 读取；
-- 边界：key 缺失时 strings.get 返回空串，带参数时按占位符规则格式化。

--- 读取插件设置，空值回落到默认值
---@param key string 键名
---@param fallback string 缺省值
---@return string 设置值或默认值
local function setting(key, fallback)
  local v = type(host_setting) == 'function' and host_setting(key) or ''
  if v == nil or v == '' then return fallback end
  return tostring(v)
end

--- 是否允许在对话里猜拳：默认开启，关掉后只保留画布猜拳
---@return boolean 是否允许对话猜拳
local function chat_enabled()
  return setting('chat_enabled', 'true') ~= 'false'
end

--- 从会话隔离缓存读取数据
---@param k string 键名
---@return string 缓存数据或空串
local function chat_get(k) return type(host_chat_get) == 'function' and host_chat_get(k) or '' end
--- 向会话隔离缓存写入数据
---@param k string 键名
---@param v any 数值
---@return table|any 处理结果
local function chat_set(k, v) if type(host_chat_set) == 'function' then host_chat_set(k, v) end end
--- 删除会话隔离缓存中的数据
---@param k string 键名
---@return table|any 处理结果
local function chat_del(k) chat_set(k, '') end

-- 用户主动结束：三款游戏插件共用同一组口语判定。只在 in_game 时检查，
-- idle 时即使文本里含石头 / 停也照原样发，不误伤普通聊天。
local STOP_WORDS = {
  '不玩', '别玩', '不猜', '别猜', '不下', '别下',
  '不想玩', '不想猜', '不想下',
  '停', '停止', '停下', '停了', '结束', '退出', '不来了', '算了',
}
--- 判断文本是否表达停止意图
---@param text string 文本
---@return boolean 是否表达停止意图
local function wants_stop(text)
  text = tostring(text or '')
  for _, w in ipairs(STOP_WORDS) do
    if text:find(w, 1, true) then return true end
  end
  return false
end

-- 未开局时识别明确想玩：只给模型一句开局指引，绝不自己改状态。
-- 去标点是为了接住我想和你玩石头，剪刀，布这种带中文逗号的说法；
-- 我今天被石头绊倒了不含完整拳名组合，不会命中。
local CN_PUNCT = { '，', '、', '。', '；', '：', '！', '？', '～', '—', '（', '）', '《', '》' }
--- 规范化意图文本
---@param text string 文本
---@return table|any 处理结果
local function normalize_intent(text)
  local t = (tostring(text or ''):gsub("[%s,.;!?~%-_'\"()]", ""))
  for _, p in ipairs(CN_PUNCT) do t = t:gsub(p, '') end
  return t
end
--- 判断文本是否表达开始意图
---@param text string 文本
---@return boolean 是否表达开始意图
local function wants_start(text)
  if wants_stop(text) then return false end
  local t = normalize_intent(text)
  for _, w in ipairs({ '石头剪刀布', '剪刀石头布', '猜拳' }) do
    if t:find(w, 1, true) then return true end
  end
  return false
end

--- 返回当前对局状态
---@return table 对局状态
local function state()
  local s = chat_get(K_STATE)
  return (s == R.AWAIT_USER or s == R.AWAIT_AI) and s or R.IDLE
end

--- 设置对局状态
---@param s string 字符串
---@return table|any 处理结果
local function setState(s) chat_set(K_STATE, s) end

--- 重置对局状态
---@return table|any 处理结果
local function reset()
  chat_del(K_USER)
  chat_del(K_INCONSISTENT)
  setState(R.IDLE)
end

-- ---------- 本会话累计战绩 ----------
-- 为什么单独存 chat：每局结束都会 reset 清掉出拳与对局状态，累计胜负要跨局保留，
-- 退出画布时告诉 AI 谁赢的比较多；只存当前会话，按会话隔离。

--- 读取累计战绩（ai 为 AI 赢、user 为玩家赢、draw 为和棋）
---@return table 战绩表
local function load_tally()
  local ok, t = pcall(json.decode, chat_get(TALLY_KEY))
  if ok and type(t) == 'table' then
    return { ai = tonumber(t.ai) or 0, user = tonumber(t.user) or 0, draw = tonumber(t.draw) or 0 }
  end
  return { ai = 0, user = 0, draw = 0 }
end

--- 记一次胜负到累计战绩
---@param kind string ai / user / draw
---@return nil 无返回值
local function bump_tally(kind)
  local t = load_tally()
  t[kind] = (t[kind] or 0) + 1
  chat_set(TALLY_KEY, json.encode(t))
end

--- 按猜拳判定结果记一次战绩：win 为 AI 赢、lose 为玩家赢、draw 为平局
---@param result string R.judge 的返回值
---@return nil 无返回值
local function count_result(result)
  if result == 'win' then bump_tally('ai')
  elseif result == 'lose' then bump_tally('user')
  elseif result == 'draw' then bump_tally('draw') end
end

--- 生成给 AI 看的累计战绩一句话；还没有分出过胜负时返回空串
---@return string 战绩文本
local function tally_text()
  local t = load_tally()
  if t.ai + t.user + t.draw == 0 then return '' end
  local leader = '双方打平'
  if t.ai > t.user then leader = '我赢的比较多'
  elseif t.user > t.ai then leader = '用户赢的比较多' end
  return strings.get('tally_text', t.ai, t.user, t.draw, leader)
end

--- on_outbound hook：在消息发出前做轻量处理
---@param ctx_json string 上下文 JSON 字符串
---@return string 处理后的上下文 JSON
-- 出站改写：只在 await_user（对局中等用户出拳）时接管。
-- idle 时返回空串 = 不接管，用户消息原样发，插件完全隐形。
function on_outbound(ctx_json)
  if not chat_enabled() then
    -- 关闭对话猜拳：清掉可能残留的对局状态，用户消息原样发，插件完全沉默。
    if R.in_game(state()) then reset() end
    return ''
  end
  if not R.in_game(state()) then return '' end
  local ok, ctx = pcall(json.decode, ctx_json or '{}')
  if not ok or type(ctx) ~= 'table' then return '' end
  local text = tostring(ctx.text or '')

  if wants_stop(text) then
    reset()
    return '用户说不想玩猜拳了，这局已经结束。别再出拳，也别调用猜拳工具；正常回应就好。'
  end
  if state() ~= R.AWAIT_USER then return '' end

  local inconsistent, moves = R.is_inconsistent(text)
  if inconsistent then
    -- 矛盾文案：不存拳、不推进状态，只标记让 on_prompt 说不坚定
    chat_set(K_INCONSISTENT, '1')
    return '他有点不坚定（出拳犹豫，别追问他到底出什么）。'
  end
  if #moves == 1 then
    chat_set(K_USER, moves[1])
    chat_del(K_INCONSISTENT)
    setState(R.AWAIT_AI)
    -- 脱敏：绝不拼原文（含拳名）。给 AI 的只有固定说明。
    return '我们正在玩猜拳。我出一个拳了，但你别猜我出什么。' ..
           '请你也出拳，明确说你出什么，并调用 rps_play 工具把你出的拳传给我。'
  end
  -- 对局中但没识别到拳：不接管，原样发
  return ''
end

--- on_prompt hook：按上下文决定注入的提示词片段
---@param ctx_json string 上下文 JSON 字符串
---@return string 含 inject_skill/fragment 的 JSON
-- 提示词增强：严格按状态机返回，idle 一律空。
function on_prompt(ctx_json)
  if not chat_enabled() then
    return json.encode({ inject_skill = false, fragment = '' })
  end
  local st = state()
  if st == R.IDLE then
    local ok, ctx = pcall(json.decode, ctx_json or '{}')
    local text = (ok and type(ctx) == 'table') and tostring(ctx.text or '') or ''
    if wants_start(text) then
      -- 只是把用户想玩告诉模型并加载 SKILL；真正开局仍必须调 rps_start。
      return json.encode({
        inject_skill = true,
        fragment = '用户明确想玩石头剪刀布。请立即调用 rps_start 工具开局，' ..
                   '不要只用文字答应来一局。开局后再引导用户出拳。',
      })
    end
    return json.encode({ inject_skill = false, fragment = '' })
  end
  if chat_get(K_INCONSISTENT) == '1' then
    chat_del(K_INCONSISTENT)
    return json.encode({
      inject_skill = false,
      fragment = '用户刚才有点不坚定（比如说本来想出剪刀，又想出布）。自然地接住，' ..
                 '别追问他到底出什么，也别出拳。这一轮不玩猜拳。',
    })
  end
  if st == R.AWAIT_AI then
    return json.encode({
      inject_skill = false,
      fragment = strings.get('await_ai_prompt'),
    })
  end
  -- await_user：已开局，等用户出拳。给 AI 一句轻提示，别主动出拳。
  return json.encode({
    inject_skill = false,
    fragment = strings.get('await_user_prompt'),
  })
end

--- 声明本插件提供的全部工具规格 JSON 数组
---@return string 工具规格 JSON 数组
function specs()
  return json.encode({
    {
      name = 'rps_start',
      brief = '开始一局石头剪刀布（只有用户明确想玩时才调用）',
      description = strings.get('start_desc'),
      parameters = { type = 'object', properties = json.object() },
    },
    {
      name = 'rps_play',
      brief = '猜拳对局中提交你（AI）出的拳并判定输赢',
      description = strings.get('play_desc'),
      parameters = { type = 'object', properties = {
        ai = { type = 'string', description = 'AI 出的拳：rock/scissors/paper 或 石头/剪刀/布' },
        choice = { type = 'string', description = 'ai 的别名，模型常写这个；同样填 rock/scissors/paper 或中文拳名' }
      } },
    },
    {
      name = 'rps_stop',
      brief = '结束当前猜拳对局，回到未开局状态',
      description = strings.get('stop_desc'),
      parameters = { type = 'object', properties = json.object() },
    },
  })
end

-- ===== 画布选择页（独立于 AI 状态机）=====
-- 画布页的中间步骤不落库、不进模型，所以这里不碰 rps.state，纯靠 args.choice 判定。
-- manifest launch: tool=rps_start, args={"mode":"canvas"}；点选按钮回传 {"mode":"canvas","choice":...}。
local CANVAS_MOVES = { R.ROCK, R.SCISSORS, R.PAPER }

--- 画布模式：让 AI 从候选中选择
---@return any 处理结果
-- 画布 AI 出拳：用会话内递增序号 + 毫秒做种子，纯 Lua LCG，避免平台 math.random 差异。
local function canvas_ai_pick()
  local seqKey = 'rps.canvas.seq'
  local seq = (tonumber(chat_get(seqKey)) or 0) + 1
  chat_set(seqKey, tostring(seq))
  local seed = 1
  if type(host_millis) == 'function' then seed = tonumber(host_millis()) or 1 end
  seed = (seed + seq * 2654435761) % 2147483647
  if seed <= 0 then seed = seed + 2147483646 end
  local r = (seed * 16807) % 2147483647
  return CANVAS_MOVES[(r % 3) + 1]
end

--- 画布模式：生成可选着法的结构化状态（按钮由 HTML 渲染）
---@return any 处理结果
local function canvas_choices()
  return json.encode({
    ok = true,
    content = '猜拳画布',
    direct_reply = { text = '出石头、剪刀还是布？' },
    panel = { text = '选一个出拳', done = false, record = false },
    canvas = { view = 'choices', choices = CANVAS_MOVES, names = R.NAMES },
  })
end

--- 画布模式：执行用户点击的着法
---@param user string|table 用户着法
---@return any 处理结果
local function canvas_play(user)
  local ai = canvas_ai_pick()
  local result = R.judge(ai, user)
  count_result(result)
  local text = R.result_text(result, ai, user)
  return json.encode({
    ok = true,
    content = text,
    direct_reply = { text = text },
    panel = { text = text, done = false, record = false },
    canvas = { view = 'result', result = result, ai = ai, user = user, names = R.NAMES },
    result = result, ai = ai, user = user,
  })
end

--- 按工具名分发到对应处理函数
---@param name string 名称
---@param args_json string 参数 JSON 字符串
---@return string 结果 JSON
function handle_tool(name, args_json)
  local ok, args = pcall(json.decode, args_json or '{}')
  if not ok or type(args) ~= 'table' then
    return json.encode({ ok = false, error = '参数不是合法 JSON' })
  end

  if name == 'rps_start' then
    -- 画布模式：点聊天+入口进选择页，或点选按钮出拳。独立于 AI 状态机。
    if args.mode == 'canvas' then
      local picked = R.detect(tostring(args.choice or ''))
      if #picked > 0 then return canvas_play(picked[1]) end
      return canvas_choices()
    end
    -- 画布退出收尾：宿主会调 review / stop。画布猜拳状态独立于 AI 状态机，
    -- review 只回本会话累计战绩（让对方知道谁赢的比较多），stop 只确认收尾，
    -- 别落进下面的正常开局逻辑，否则退出画布会偷偷开一局 AI 猜拳。
    if args.action == 'review' then
      local tally = tally_text()
      if tally == '' then return json.encode({ ok = true, review = '' }) end
      return json.encode({
        ok = true,
        review = tally .. strings.get('tally_only_guide'),
        review_input = strings.get('tally_input'),
      })
    end
    if args.action == 'stop' then return json.encode({ ok = true, stopped = true }) end
    if not chat_enabled() then
      return json.encode({
        ok = false,
        error = strings.get('chat_disabled'),
      })
    end
    -- 分支保护：模型在对局中常误调 start，不能无条件 reset + 重发开局 SVG，
    -- 否则用户已出的拳会被清掉、界面还像重新开局。按 state 给出下一步指引。
    local st = state()
    if R.in_game(st) then
      local nextStep = (st == R.AWAIT_AI)
        and '用户已经出拳，请直接调用 rps_play 提交你出的拳。'
        or '用户还没出拳，请等用户出拳；不要替他出。'
      local guidance = (st == R.AWAIT_AI)
        and '用户已经出拳。请立即调用一次 rps_play，参数 ai 填你出的拳（rock/scissors/paper）；' ..
             '不要调用 rps_start，也不要把流程说明转述给用户。'
        or '用户还没出拳。本轮不要调用任何工具，自然回复并等待用户出拳；' ..
           '不要调用 rps_start 或 rps_play，也不要把流程说明转述给用户。'
      return json.encode({
        ok = false,
        already_started = true,
        state = st,
        -- 流程引导：宿主不当成插件故障、不显示失败灰字，直接用来纠正下一轮工具调用。
        flow_guide = true,
        guidance = guidance,
        content = strings.get('already_started_content') .. nextStep ..
                  '如果对方明确要结束，先调用 rps_stop，再重新开局。',
      })
    end
    reset()
    setState(R.AWAIT_USER)
    -- 同样用 direct_reply 上屏：实测 deepseek-flash 在开局工具回填后也常吐空白。
    return json.encode({
      ok = true,
      content = strings.get('start_content'),
      direct_reply = { text = strings.get('start_reply') },
    })
  end

  if name == 'rps_stop' then
    if not chat_enabled() then
      reset()
      return json.encode({ ok = true, stopped = true, content = strings.get('chat_disabled') })
    end
    local was = R.in_game(state())
    reset()
    return json.encode({
      ok = true,
      stopped = true,
      content = was and '猜拳已结束。' or '当前没有进行中的猜拳对局，已保持未开局状态。',
    })
  end

  if name == 'rps_play' then
    if not chat_enabled() then
      return json.encode({ ok = false, error = strings.get('chat_disabled') })
    end
    local st = state()
    if st == R.IDLE then
      return json.encode({
        ok = false,
        state = st,
        flow_guide = true,
        guidance = '现在没有进行中的猜拳。若用户明确想玩，请调用一次 rps_start 开局；' ..
                   '否则本轮不要调用任何工具，直接正常回复。',
        content = '现在没有进行中的猜拳对局。如果对方明确想玩，请先调用 rps_start 开局，' ..
                  '等对方出拳后再调用 rps_play；不要反复重试。',
      })
    end
    if st == R.AWAIT_USER then
      return json.encode({
        ok = false,
        state = st,
        flow_guide = true,
        guidance = '用户还没出拳。本轮不要调用任何工具，自然回复并等待用户出拳，不要反复调用 rps_play。',
        content = '用户还没出拳，先等他出；现在调用 rps_play 会失败，不要反复重试。',
      })
    end
    local user = chat_get(K_USER)
    if user == '' then
      return json.encode({
        ok = false,
        flow_guide = true,
        guidance = '用户还没出拳。本轮不要调用任何工具，等用户明确出拳后再处理。',
        content = '用户还没出拳，先等他出。',
      })
    end
    -- 模型常把你出什么写成 choice；两个 key 都收，别因为参数名不一致就判调用失败。
    local aiMoves = R.detect(tostring(args.ai or args.choice or args.move or ''))
    if #aiMoves == 0 then
      return json.encode({ ok = false, error = '请给出你出的拳：rock / scissors / paper。' })
    end
    local ai = aiMoves[1]
    local result = R.judge(ai, user)
    count_result(result)
    -- 判负结果主文案不变，另附一行带花括号转义与两位小数的战绩摘要。
    local score = (result == 'win') and 1.0 or ((result == 'draw') and 0.5 or 0.0)
    local resultText = R.result_text(result, ai, user)
      .. strings.get('round_note', R.NAMES[ai], R.NAMES[user], score)
    reset()  -- 判完回 idle
    -- 实测 deepseek-flash 在 tool_calls 回填后常只吐空白（连空输出重生成也拿不到结果），
    -- 所以判负结果用 direct_reply 直接上屏，不再赌第二次模型生成。
    return json.encode({
      ok = true,
      content = resultText,
      direct_reply = { text = resultText },
      result = result,
      ai = ai,
      user = user,
    })
  end

  return json.encode({ ok = false, error = '未知工具：' .. tostring(name) })
end

--- 处理工具调用
---@param args_json string 参数 JSON 字符串
---@return string 结果 JSON
-- 老协议兼容：单工具回退时默认当作 rps_play（rps_start 走 specs 多工具通道）
function handle(args_json) return handle_tool('rps_play', args_json) end
