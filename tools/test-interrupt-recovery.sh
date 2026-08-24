#!/bin/bash
# 回歸測試：「錄製過程在捲上去之後、捲回之前被中斷時，
# record-fixtures.py 必須把 Mac 上該 pane 的捲動位置復原到底部」。
#
# 這是舊版測試（N7 code review finding）的重寫，修正了讓它變成假綠燈的 5 個問題：
#
#   (a) 舊版驗證時讀的是錄製「開頭」寫入的 snapshot.json（那時 offset 本來就是 0），
#       從未查過中斷之後的即時狀態。
#       → 修正：中斷之後直接呼叫 `herdr api snapshot`，不讀任何先前寫下的檔案。
#
#   (b) 舊版用 `record-fixtures.py ... &` 把它丟進 bash 背景工作，再用 `kill -INT $PID`。
#       這個 SIGINT 實際上從未生效：POSIX shell 對非互動 script 的背景工作，
#       預設會把子行程的 SIGINT/SIGQUIT 設成 SIG_IGN；CPython 啟動時偵測到
#       繼承的 SIG_IGN 就不會覆蓋成預設處理常式，所以 time.sleep() 永遠不會被
#       KeyboardInterrupt 打斷 —— 整段錄製流程會安靜跑完，`kill` 回報成功但毫無作用。
#       （已用最小重現腳本驗證：`cmd &; kill -INT $!` 時子行程 disposition 是
#       SIG_IGN；改用 Python `subprocess.Popen` 直接啟動 + `send_signal()` 則
#       disposition 是預設，SIGINT 會如期觸發 KeyboardInterrupt。）
#       → 修正：改用 python3 的 subprocess.Popen 直接啟動子行程並呼叫
#       proc.send_signal(SIGINT)，不透過 bash 的背景工作機制。
#
#   (c) 因為 (a)(b) 同時失效，舊版永遠 exit 0，測不到任何東西。
#
#   (d) 舊版寫死 `rect == (149, 46)`，pane 尺寸一變就會變成假紅燈。
#       → 修正：測試開始時先查一次即時 rect，結束後與那個值比對。
#
#   (e) 舊版讓 record-fixtures.py 直接寫進 HerdrRemoteTests/Fixtures/，
#       每次跑測試都會覆寫已驗證的 fixtures。
#       → 修正：record-fixtures.py 的 OUT 路徑是相對於 cwd 的
#       （`pathlib.Path("HerdrRemoteTests/Fixtures")`），不需要改 record-fixtures.py
#       本身 —— 只要把子行程的 cwd 換成一個隔離的 tmp 目錄，它就會在 tmp 目錄底下
#       建立自己的 HerdrRemoteTests/Fixtures/，完全不碰真正的 fixtures。跑完後
#       本腳本會逐位元組比對 Fixtures 目錄的 checksum，證明沒被動過。
#
# 用法：
#   tools/test-interrupt-recovery.sh [pane_id] [interrupt_delay_seconds]
#   預設 pane_id=w1:p1，interrupt_delay=2.0（落在「scroll up 送出後、
#   第一次 snapshot() 查詢回來前」的脆弱窗口 1.5-2.5 秒內）。
#
# 退出碼：0 = 全部檢查通過；非 0 = 至少一項檢查失敗（詳見輸出，stderr 會有診斷訊息）。
#
# 安全性：不論測試通過與否，最後都會用一條獨立於 record-fixtures.py 的
# control 連線把 pane 強制捲回底部，確保不會留給使用者一個半捲的畫面。

set -u -o pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
FIXTURES_DIR="$REPO_ROOT/HerdrRemoteTests/Fixtures"
PANE_ID="${1:-w1:p1}"
INTERRUPT_DELAY="${2:-2.0}"

fixtures_checksum() {
  if [ -d "$FIXTURES_DIR" ]; then
    find "$FIXTURES_DIR" -type f -exec shasum -a 256 {} \; | sort
  fi
}

echo "=== 0. 記錄測試前 HerdrRemoteTests/Fixtures/ 的逐位元組校驗碼 ==="
BEFORE_SUM="$(fixtures_checksum)"
echo "$BEFORE_SUM"
echo ""

python3 - "$PANE_ID" "$REPO_ROOT" "$INTERRUPT_DELAY" <<'PYEOF'
import json, os, pathlib, signal, subprocess, sys, tempfile, time

# 本機 herdr 的路徑。用 `which herdr` 查出來，或設環境變數 HERDR 覆蓋。
HERDR="${HERDR:-/opt/homebrew/bin/herdr}"
PANE_ID = sys.argv[1]
REPO_ROOT = sys.argv[2]
INTERRUPT_DELAY = float(sys.argv[3])
SCRIPT = os.path.join(REPO_ROOT, "tools", "record-fixtures.py")

checks = []


def check(name: str, ok: bool, detail: str = "") -> None:
    checks.append(ok)
    status = "PASS" if ok else "FAIL"
    suffix = f" — {detail}" if detail else ""
    print(f"[{status}] {name}{suffix}")


def snapshot() -> dict:
    r = subprocess.run([HERDR, "api", "snapshot"], capture_output=True, text=True, check=True)
    return json.loads(r.stdout)


def pane_state(snap: dict, pane_id: str):
    offset = None
    rect = None
    for p in snap["result"]["snapshot"]["panes"]:
        if p.get("pane_id") == pane_id:
            offset = p.get("scroll", {}).get("offset_from_bottom")
    for layout in snap["result"]["snapshot"]["layouts"]:
        for p in layout["panes"]:
            if p.get("pane_id") == pane_id:
                r = p.get("rect", {})
                rect = (r.get("width"), r.get("height"))
    return offset, rect


def restore_to_bottom(pane_id: str, cols: int, rows: int, offset: int) -> None:
    """安全網：獨立於 record-fixtures.py 的一條 control 連線，強制把 pane 捲回底部。"""
    proc = subprocess.Popen(
        [HERDR, "terminal", "session", "control", pane_id, "--cols", str(cols), "--rows", str(rows)],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    try:
        proc.stdin.write(json.dumps({"type": "terminal.scroll", "direction": "down", "lines": offset}) + "\n")
        proc.stdin.flush()
        time.sleep(1.5)
        proc.stdin.write(json.dumps({"type": "terminal.release"}) + "\n")
        proc.stdin.flush()
    except (BrokenPipeError, OSError) as e:
        print(f"警告：安全網復原時無法送指令：{e}", file=sys.stderr)
    finally:
        try:
            proc.stdin.close()
        except Exception:
            pass
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            try:
                proc.kill()
            except ProcessLookupError:
                pass


print("=== 1. 取得測試開始時的即時狀態（不寫死尺寸）===")
snap0 = snapshot()
offset0, rect0 = pane_state(snap0, PANE_ID)
if rect0 is None or None in rect0:
    print(f"錯誤：找不到 {PANE_ID} 的 layout rect", file=sys.stderr)
    sys.exit(2)
cols, rows = rect0
print(f"{PANE_ID} 初始 rect = {cols}x{rows}, offset_from_bottom = {offset0}")

tmp_dir = tempfile.mkdtemp(prefix="herdr-interrupt-test-")
print(f"隔離工作目錄（record-fixtures.py 的相對輸出路徑會落在這裡，不動真正的 Fixtures）: {tmp_dir}")

print(f"\n=== 2. 用 subprocess.Popen 直接啟動 record-fixtures.py（cwd={tmp_dir}）===")
t_launch = time.time()
proc = subprocess.Popen(
    [sys.executable, SCRIPT, PANE_ID],
    cwd=tmp_dir,
    stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
)

print(f"等待 {INTERRUPT_DELAY:.1f}s（脆弱窗口：scroll up 送出後、第一次 snapshot() 回來前，約 1.5-2.5 秒）...")
time.sleep(INTERRUPT_DELAY)

t_signal = time.time()
print(f"送出 SIGINT（距啟動 {t_signal - t_launch:.2f}s）")
proc.send_signal(signal.SIGINT)

timed_out = False
try:
    stdout, stderr = proc.communicate(timeout=15)
except subprocess.TimeoutExpired:
    timed_out = True
    proc.kill()
    stdout, stderr = proc.communicate()
t_exit = time.time()
elapsed_after_signal = t_exit - t_signal

print(f"子行程結束：returncode={proc.returncode}, 訊號後耗時 {elapsed_after_signal:.2f}s")
if stdout.strip():
    print("--- 子行程 stdout ---")
    print(stdout.strip())
if stderr.strip():
    print("--- 子行程 stderr（末 1000 字，中斷時應含 KeyboardInterrupt traceback）---")
    print(stderr.strip()[-1000:])

print("\n=== 3. 驗證中斷本身確實生效（不能只看 exit code 剛好非 0 這種巧合）===")
check("子行程沒有逾時失控", not timed_out, f"timed_out={timed_out}")
check("returncode 非 0（代表被 KeyboardInterrupt 中斷，而非正常執行完 main()）",
      proc.returncode != 0, f"returncode={proc.returncode}")
check("stdout 沒有出現完成訊息「錄到」（代表沒有跑完全程寫出 frames.ndjson）",
      "錄到" not in stdout, f"stdout={stdout.strip()!r}")
isolated_frames = pathlib.Path(tmp_dir) / "HerdrRemoteTests" / "Fixtures" / "frames.ndjson"
check("隔離目錄底下沒有產生 frames.ndjson（代表流程沒有走到最後的寫檔）",
      not isolated_frames.exists(), f"path={isolated_frames}")
check("訊號後在合理時間內結束（< 8s，遠低於完整錄製的 ~9s+）",
      elapsed_after_signal < 8, f"elapsed_after_signal={elapsed_after_signal:.2f}s")

print("\n=== 4. 查詢中斷後的即時狀態（直接呼叫 herdr api snapshot，不讀任何檔案）===")
snap1 = snapshot()
offset1, rect1 = pane_state(snap1, PANE_ID)
print(f"{PANE_ID} 中斷後即時 offset_from_bottom = {offset1}, rect = {rect1}")

check("捲動位置已由 record-fixtures.py 自行復原到底部（offset_from_bottom == 0）",
      offset1 == 0, f"實際值={offset1}")
check("pane 尺寸未被改動（與測試開始時的即時 rect 比對，不寫死數字）",
      rect1 == (cols, rows), f"初始={cols}x{rows}, 中斷後={rect1}")

print("\n=== 5. 安全網：不論上面結果如何，都確保 pane 最終停在底部 ===")
if offset1 is None or offset1 > 0:
    restore_offset = offset1 if isinstance(offset1, int) and offset1 > 0 else (rect1 and 999999) or 0
    print(f"offset_from_bottom={offset1}，用獨立連線強制捲回底部")
    # 用一個足夠大的行數確保捲到底（herdr 對超出 scrollback 的捲動量會自行夾住），
    # 若能取得實際 offset 就用實際值，取不到就用一個保守的大值。
    restore_lines = offset1 if isinstance(offset1, int) and offset1 > 0 else 100000
    restore_to_bottom(PANE_ID, cols, rows, restore_lines)
    snap2 = snapshot()
    offset2, rect2 = pane_state(snap2, PANE_ID)
    print(f"安全網執行後 offset_from_bottom = {offset2}, rect = {rect2}")
    if offset2 != 0:
        print(f"警告：安全網未能把 {PANE_ID} 完全捲回底部（offset={offset2}），請手動確認！", file=sys.stderr)
else:
    print("offset_from_bottom 已是 0，不需安全網介入")

print("\n=== 中斷恢復測試總結 ===")
overall_ok = all(checks)
print("PASS" if overall_ok else "FAIL", f"（{sum(checks)}/{len(checks)} 項檢查通過）")
sys.exit(0 if overall_ok else 1)
PYEOF
CORE_EXIT=$?

echo ""
echo "=== 6. 驗證 HerdrRemoteTests/Fixtures/ 未被覆寫（逐位元組比對）==="
AFTER_SUM="$(fixtures_checksum)"
if [ "$BEFORE_SUM" == "$AFTER_SUM" ]; then
  echo "[PASS] Fixtures 內容與測試前逐位元組相同"
  FIXTURES_OK=0
else
  echo "[FAIL] HerdrRemoteTests/Fixtures/ 內容被改動！" >&2
  echo "--- 差異（before vs after checksum）---" >&2
  diff <(echo "$BEFORE_SUM") <(echo "$AFTER_SUM") >&2
  FIXTURES_OK=1
fi

echo ""
if [ "$CORE_EXIT" -eq 0 ] && [ "$FIXTURES_OK" -eq 0 ]; then
  echo "=== 總結：PASS ==="
  exit 0
else
  echo "=== 總結：FAIL (core_exit=${CORE_EXIT}, fixtures_ok=${FIXTURES_OK}) ===" >&2
  exit 1
fi
