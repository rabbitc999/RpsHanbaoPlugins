#!/usr/bin/env python3
"""在桌面 Lua 解释器里跑公共工具库单测（tools/lua_util_test.lua）。

不需要模拟器：dofile App 注入的同一份 assets/lua/plugin_util.lua，逐项断言。
"""

from __future__ import annotations

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
UTIL_LUA = ROOT / "tools/lua/plugin_util.lua"
TEST_LUA = ROOT / "tools/lua_util_test.lua"
def find_lua54() -> Path:
    """定位 Lua 5.4 解释器：环境变量 LUA54 → PATH → 相邻工作区构建产物。"""
    import os
    import shutil

    env = os.environ.get("LUA54", "").strip()
    if env and Path(env).is_file():
        return Path(env)
    for name in ("lua54", "lua54.exe", "lua5.4"):
        found = shutil.which(name)
        if found:
            return Path(found)
    for sibling in sorted(ROOT.parent.iterdir()):
        if not sibling.is_dir():
            continue
        for name in ("lua54.exe", "lua54"):
            candidate = sibling / "android-lua/target/release" / name
            if candidate.is_file():
                return candidate
    raise SystemExit("未找到 lua54：设置 LUA54 环境变量或把它放进 PATH")
LUA_EXE = find_lua54()


def main() -> int:
    """调用桌面 Lua 解释器运行公共工具库单测；返回进程退出码，缺解释器返回 2。"""
    if not LUA_EXE.is_file():
        print(f"缺少 Lua 解释器：{LUA_EXE}", file=sys.stderr)
        return 2
    proc = subprocess.run(
        [str(LUA_EXE), str(TEST_LUA), str(UTIL_LUA)],
        capture_output=True,
        text=True,
        encoding="utf-8",
        errors="replace",
    )
    if proc.stdout:
        print(proc.stdout, end="")
    if proc.returncode != 0:
        print(proc.stderr, file=sys.stderr, end="")
        return proc.returncode
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
