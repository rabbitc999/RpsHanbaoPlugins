#!/usr/bin/env python3
"""插件长文案库 strings.* 的 Lua 单测：string.lua 表读取、转义与占位符格式化。

覆盖 {:2F} / {1} / {} / {{ }} / \n 等约定，确保 Android 与 CLI 注入的同一份
plugin_strings_lib.lua 行为一致，且所有插件的 string.lua 都能加载。
"""

from __future__ import annotations

import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
STRINGS_LIB = ROOT / "app/src/main/assets/lua/plugin_strings_lib.lua"
LUA_EXE = ROOT / "android-lua/target/release/lua54.exe"

LUA_TEST = r"""
local strings = dofile(strings_lib)
local function eq(a, b, msg)
  assert(a == b, (msg or 'assert') .. ': expected ' .. tostring(b) .. ', got ' .. tostring(a))
end

-- ---- 占位符格式化 ----
eq(strings.format('数值{:2F}，第2个参数位置{1}', 3.14159, '乙'), '数值3.14，第2个参数位置乙')
eq(strings.format('{}+{}={}', 1, 2, 3), '1+2=3')
eq(strings.format('{1} 与 {0}', '甲', '乙'), '乙 与 甲')
eq(strings.format('{:.2} / {:.1}', 1.2345, 9.87), '1.23 / 9.9')
eq(strings.format('{:03d}', 7), '007')
eq(strings.format('{{字面}}与}}括号{{'), '{字面}与}括号{')
eq(strings.format('第一行\n第二行\t"引号"'), '第一行\n第二行\t"引号"')
eq(strings.format('缺失参数[{}]', nil), '缺失参数[]')
eq(strings.format('{1:2F}', 8.888, 12.345), '12.35')

-- ---- string.lua 表读取 ----
local t = strings.load([==[
-- ---- 工具规格描述 ----
sum = '{}+{}={}'
float = '数值{:2F}，第2个参数位置{1}'
brace = '{{字面}}'
escaped = '第一行\n第二行\t"引号"\\反斜杠'
literal = [[C:\path\n]]
group = { nested = '分组\n{0}' }
]==])
eq(t.sum, '{}+{}={}')
eq(t.float, '数值{:2F}，第2个参数位置{1}')
eq(t.brace, '{{字面}}')
eq(t.escaped, '第一行\n第二行\t"引号"\\反斜杠')
eq(t.literal, 'C:\\path\\n')
eq(t.group.nested, '分组\n{0}')
eq(strings.format(t.sum, 2, 3, 5), '2+3=5')
eq(strings.format(t.float, 3.14159, '乙'), '数值3.14，第2个参数位置乙')
eq(strings.format(t.brace), '{字面}')

-- ---- strings.get / has 与 host_read_asset 联调 ----
eq(strings.has('sum'), true)
eq(strings.has('missing'), false)
eq(strings.get('missing'), '')
eq(strings.get('sum', 4, 5, 9), '4+5=9')
eq(strings.get('group.nested', '参数'), '分组\n参数')
eq(strings.get('escaped'), '第一行\n第二行\t"引号"\\反斜杠')
eq(strings.load('broken = ').broken, nil)

print('STRINGS_TEST_OK\t21')
"""


def main() -> int:
    """在桌面 Lua 5.4 下执行 strings 库单测，并校验全部插件 string.lua 可加载。"""
    if not LUA_EXE.is_file():
        raise SystemExit(f"缺少 lua54：{LUA_EXE}")
    with tempfile.TemporaryDirectory(dir=str(ROOT / ".tmp-build")) as tmp:
        work = Path(tmp)
        (work / "strings_test.lua").write_text(LUA_TEST, encoding="utf-8")
        (work / "string.lua").write_text(
            "-- ---- 文案表 ----\n"
            "sum = '{}+{}={}'\n"
            "float = '数值{:2F}，第2个参数位置{1}'\n"
            "brace = '{{字面}}'\n"
            "escaped = '第一行\\n第二行\\t\"引号\"\\\\反斜杠'\n"
            "group = { nested = '分组\\n{0}' }\n",
            encoding="utf-8",
        )
        script = (
            "strings_lib = ...\n"
            "function host_read_asset(rel)\n"
            "  local f = io.open('string.lua', 'r'); if not f then return nil end\n"
            "  local s = f:read('*a'); f:close(); return s\n"
            "end\n"
            "dofile('strings_test.lua')\n"
        )
        (work / "runner.lua").write_text(script, encoding="utf-8")
        r = subprocess.run(
            [str(LUA_EXE), str(work / "runner.lua"), str(STRINGS_LIB)],
            cwd=str(work),
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="replace",
        )
        if r.returncode != 0 or "STRINGS_TEST_OK\t21" not in r.stdout:
            raise SystemExit(f"strings 库单测失败：\n{r.stdout}\n{r.stderr}")
        print(r.stdout.strip())

    check = (
        "local strings_lib, p = ...\n"
        "local strings = dofile(strings_lib)\n"
        "local f = assert(io.open(p, 'r'))\n"
        "local text = f:read('*a'); f:close()\n"
        "local t = strings.load(text)\n"
        "assert(type(t) == 'table')\n"
        "local count = 0\n"
        "for _, v in pairs(t) do if type(v) == 'string' then count = count + 1 end end\n"
        "assert(count > 0, '文案表为空')\n"
        "print('STRING_LUA_OK\\t' .. count)\n"
    )
    with tempfile.TemporaryDirectory(dir=str(ROOT / ".tmp-build")) as tmp:
        checker = Path(tmp) / "check.lua"
        checker.write_text(check, encoding="utf-8")
        files = sorted((ROOT / "plugins").glob("*/string.lua"))
        for item in files:
            r = subprocess.run(
                [str(LUA_EXE), str(checker), str(STRINGS_LIB), str(item)],
                cwd=str(ROOT),
                capture_output=True,
                text=True,
                encoding="utf-8",
                errors="replace",
            )
            if r.returncode != 0 or "STRING_LUA_OK" not in r.stdout:
                raise SystemExit(f"插件文案加载失败 {item}：\n{r.stdout}\n{r.stderr}")
        print(f"PLUGIN_STRING_LUA_OK\t{len(files)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
