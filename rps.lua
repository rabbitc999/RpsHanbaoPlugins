-- 石头剪刀布的纯规则：解析用户文案、判胜负、矛盾检测。
-- 不依赖 host_*，桌面 Lua 可直接单测。

local M = {}

M.ROCK, M.SCISSORS, M.PAPER = 'rock', 'scissors', 'paper'

-- 对局状态机：idle → await_user → await_ai → idle。
-- 只有处于对局中（await_user / await_ai）插件才生效，idle 时完全静默。
M.IDLE, M.AWAIT_USER, M.AWAIT_AI = 'idle', 'await_user', 'await_ai'
--- 判断当前是否处于对局中
---@param state table 状态对象
---@return boolean 判断结果
function M.in_game(state) return state == M.AWAIT_USER or state == M.AWAIT_AI end

local NAMES = {
  rock = '石头', scissors = '剪刀', paper = '布',
}
M.NAMES = NAMES

-- 中文别名 → 规范拳名（含常见口语）
local ALIAS = {
  ['石头'] = 'rock', ['锤子'] = 'rock', ['拳头'] = 'rock', ['rock'] = 'rock',
  ['剪刀'] = 'scissors', ['剪子'] = 'scissors', ['scissors'] = 'scissors',
  ['布'] = 'paper', ['包袱'] = 'paper', ['paper'] = 'paper',
}

--- 从文本中检测目标内容
---@param text string 文本
---@return string|nil 检测结果或 nil
-- 把一段文案里出现的所有拳按出现顺序抽出来（去重后返回规范名数组）
function M.detect(text)
  text = tostring(text or '')
  local found, seen = {}, {}
  -- 按UTF-8逐字符扫中文别名（ASCII 别名另按单词边界匹配）
  local i = 1
  local len = #text
  while i <= len do
    local matched = nil
    -- 优先匹配两字中文别名
    for alias, _ in pairs(ALIAS) do
      if #alias > 1 and alias:sub(1, 1):byte() >= 0x80 then
        if text:sub(i, i + #alias - 1) == alias then
          matched = alias
          break
        end
      end
    end
    if matched then
      local norm = ALIAS[matched]
      if not seen[norm] then seen[norm] = true; found[#found + 1] = norm end
      i = i + #matched
    else
      i = i + 1
    end
  end
  -- ASCII 别名（rock/scissors/paper），忽略大小写
  local lower = text:lower()
  for _, norm in ipairs({ 'rock', 'scissors', 'paper' }) do
    if lower:find(norm, 1, true) and not seen[norm] then
      seen[norm] = true; found[#found + 1] = norm
    end
  end
  return found
end

--- 判断inconsistent
---@param text string 文本
---@return boolean 判断结果
-- 矛盾文案：出现 2 种及以上不同的拳
function M.is_inconsistent(text)
  local found = M.detect(text)
  return #found >= 2, found
end

--- 判断两个标记是否一致
---@param a any 对象 A
---@param b any 对象 B
---@return boolean 是否一致
-- 判定：a 对 b 的结果，返回 'win' / 'lose' / 'draw'
function M.judge(a, b)
  if a == b then return 'draw' end
  if (a == M.ROCK and b == M.SCISSORS) or
     (a == M.SCISSORS and b == M.PAPER) or
     (a == M.PAPER and b == M.ROCK) then
    return 'win'
  end
  return 'lose'
end

--- 格式化结果文本
---@param result table 结果
---@param aiMove table AI 着法
---@param userMove table 用户着法
---@return string 结果文本
function M.result_text(result, aiMove, userMove)
  local prefix = '我出' .. (NAMES[aiMove] or '?') .. '，你出' .. (NAMES[userMove] or '?') .. '。'
  if result == 'win' then return prefix .. '这局我赢了。'
  elseif result == 'lose' then return prefix .. '这局你赢了。'
  else return prefix .. '平局。' end
end

return M
