#!/usr/bin/env python3
"""從本機真實 Herdr 錄製測試用 fixtures。

用法: python3 tools/record-fixtures.py <pane_id>
建議挑一個 idle 的 claude pane（scrollback 充足），例如 w1:p1。
"""
import json, subprocess, sys, time, pathlib, threading

import os
# 本機 herdr 的路徑。跟 app 一樣不能靠 PATH（見 RemoteCommand 的說明）。
# 用 `which herdr` 查出來，或設環境變數 HERDR 覆蓋。
HERDR = os.environ.get("HERDR", "/opt/homebrew/bin/herdr")
OUT = pathlib.Path("HerdrRemoteTests/Fixtures")


def snapshot() -> dict:
    """F3: Add diagnostic messages for snapshot() errors."""
    try:
        r = subprocess.run([HERDR, "api", "snapshot"], capture_output=True, text=True, check=True)
        return json.loads(r.stdout)
    except FileNotFoundError:
        raise SystemExit(f"錯誤：找不到 herdr 執行檔：{HERDR}")
    except subprocess.CalledProcessError as e:
        raise SystemExit(f"錯誤：herdr api snapshot 失敗（exit code {e.returncode}）\nstderr: {e.stderr[:500]}")
    except json.JSONDecodeError as e:
        raise SystemExit(f"錯誤：herdr 輸出不是有效的 JSON：{e}")


def geometry(snap: dict, pane_id: str) -> tuple[int, int]:
    for layout in snap["result"]["snapshot"]["layouts"]:
        for p in layout["panes"]:
            if p["pane_id"] == pane_id:
                return p["rect"]["width"], p["rect"]["height"]
    raise SystemExit(f"找不到 {pane_id} 的 layout rect")


def get_pane_offset(snap: dict, pane_id: str) -> int:
    """從 snapshot 讀取 pane 的 offset_from_bottom。"""
    for pane in snap["result"]["snapshot"]["panes"]:
        if pane.get("pane_id") == pane_id:
            return pane.get("scroll", {}).get("offset_from_bottom", 0)
    raise SystemExit(f"找不到 {pane_id} 的 scroll 資訊")


def main() -> None:
    if len(sys.argv) != 2:
        raise SystemExit(__doc__)
    pane_id = sys.argv[1]
    OUT.mkdir(parents=True, exist_ok=True)

    snap = snapshot()
    (OUT / "snapshot.json").write_text(json.dumps(snap, ensure_ascii=False, indent=2))
    cols, rows = geometry(snap, pane_id)
    print(f"{pane_id} rect = {cols}x{rows}")

    proc = subprocess.Popen(
        [HERDR, "terminal", "session", "control", pane_id, "--cols", str(cols), "--rows", str(rows)],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )

    # F4: Non-blocking stdout reading with reader thread
    output_buffer = []
    reader_stop = threading.Event()

    def read_stdout():
        """持續讀取 stdout 到 buffer，避免 pipe buffer 滿而卡死。

        reader_stop 旗標擋不住阻塞中的 readline()，因為 stdout 的 EOF 才是真正的喚醒信號。
        但這個流程安全，因為 finally 會先 wait/kill child，stdout 隨即 EOF，thread 才會醒。
        """
        try:
            while not reader_stop.is_set():
                line = proc.stdout.readline()
                if not line:
                    break
                output_buffer.append(line)
        except Exception as e:
            print(f"警告：reader thread 錯誤：{e}", file=sys.stderr)

    reader_thread = threading.Thread(target=read_stdout, daemon=True)
    reader_thread.start()

    def send(obj: dict) -> None:
        try:
            proc.stdin.write(json.dumps(obj) + "\n")
            proc.stdin.flush()
        except (BrokenPipeError, OSError) as e:
            raise SystemExit(f"錯誤：無法送指令給 herdr：{e}")

    # F1: Track scroll state for recovery - flag meaning: "might have scrolled up, must verify on exit"
    scroll_state = {"scrolled_up": False, "offset": 0}

    try:
        # 首幀（full）會立刻到；再捲動製造增量幀，然後捲回原位。
        time.sleep(1.5)

        # N4: Set flag BEFORE sending scroll command (covers entire window including sleep and snapshot)
        scroll_state["scrolled_up"] = True
        send({"type": "terminal.scroll", "direction": "up", "lines": 15})
        time.sleep(1.5)

        # F2: Scroll back verification - 查詢實際 offset_from_bottom 並據此捲回
        snap_after_up = snapshot()
        actual_offset = get_pane_offset(snap_after_up, pane_id)
        scroll_state["offset"] = actual_offset
        print(f"捲動後 offset_from_bottom = {actual_offset}")

        if actual_offset > 0:
            send({"type": "terminal.scroll", "direction": "down", "lines": actual_offset})
            time.sleep(1.5)

            # 驗證是否真的回到 0，若未回則再補一次
            snap_after_down = snapshot()
            final_offset = get_pane_offset(snap_after_down, pane_id)
            if final_offset != 0:
                print(f"警告：首次捲回後 offset_from_bottom 仍為 {final_offset}，再補一次")
                send({"type": "terminal.scroll", "direction": "down", "lines": final_offset})
                time.sleep(1.5)
                # N5: Re-verify after retry to confirm we reached 0
                snap_final = snapshot()
                final_offset = get_pane_offset(snap_final, pane_id)

            # N5: Only clear flag when confirmed final_offset == 0
            if final_offset == 0:
                scroll_state["scrolled_up"] = False

        else:
            print("pane 已在底部，不需捲回")
            scroll_state["scrolled_up"] = False

        time.sleep(1.5)
        send({"type": "terminal.release"})

    finally:
        # N4: Attempt recovery before cleanup - query actual offset and recover if needed
        try:
            if scroll_state.get("scrolled_up"):
                # Try to query actual offset to determine if recovery is needed
                actual_offset_recovery = None
                try:
                    snap_recovery = snapshot()
                    actual_offset_recovery = get_pane_offset(snap_recovery, pane_id)
                except Exception:
                    # Query failed, fall back to recorded offset value
                    actual_offset_recovery = scroll_state.get("offset", 0)

                # If offset > 0, must scroll back to restore pane position
                if actual_offset_recovery > 0 and proc.poll() is None:
                    try:
                        proc.stdin.write(json.dumps({"type": "terminal.scroll", "direction": "down", "lines": actual_offset_recovery}) + "\n")
                        proc.stdin.flush()
                    except (BrokenPipeError, OSError):
                        pass  # Process 已死或 stdin 已關，只能靠下面的 release

            # 嘗試送 terminal.release（無論狀態如何）
            if proc.poll() is None:
                try:
                    proc.stdin.write(json.dumps({"type": "terminal.release"}) + "\n")
                    proc.stdin.flush()
                except (BrokenPipeError, OSError):
                    pass  # Process 已死，release 無法送出
        except Exception:
            pass  # 恢復動作本身失敗不能遮蔽原始例外

        # 清理 process
        reader_stop.set()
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
                pass  # Process 已結束，不用 kill

        # Minor: 等待 reader thread 完整結束，確保 buffer 完整讀取，再讀取 buffer 避免並行
        reader_thread.join(timeout=2)

    out = "".join(output_buffer)
    (OUT / "frames.ndjson").write_text(out)
    print(f"錄到 {len(out.splitlines())} 行")


if __name__ == "__main__":
    main()
