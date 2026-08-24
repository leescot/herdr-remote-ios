#!/bin/sh
# authorized_keys 的 forced command：只放行這個 app 會用到的 herdr 呼叫。
#
# 目的：這把 SSH 金鑰是放在手機上的。手機掉了、或金鑰不小心外流，攻擊者拿到的
# 應該是「能操作 herdr」而不是「能在我的 Mac 上開 shell」。
#
# 裝法（在跑著 herdr 的那台 Mac 上）：
#
#   1. 把這個檔案放到固定位置並給執行權限：
#        install -m 755 tools/herdr-only-shell.sh ~/.ssh/herdr-only-shell.sh
#
#   2. 改下面那行 HERDR 成 `which herdr` 的輸出。
#
#   3. 在 ~/.ssh/authorized_keys 裡，**只對這一把金鑰**加上限制：
#        restrict,command="/Users/你/.ssh/herdr-only-shell.sh" ssh-ed25519 AAAA... herdr ios app
#
#      `restrict` 關掉 port forwarding、agent forwarding、PTY、X11 ——
#      這個 app 一樣都不需要（它只用 exec channel）。
#
# 這道防線擋得住什麼、擋不住什麼，見 README 的「安全性」一節。

set -eu

# 必須跟 app 的 HERDR_BINARY_PATH 完全一致。
HERDR="/opt/homebrew/bin/herdr"

cmd="${SSH_ORIGINAL_COMMAND:-}"

reject() {
	printf 'herdr-only-shell: 拒絕執行 %s\n' "$1" >&2
	exit 126
}

[ -n "$cmd" ] && [ -x "$HERDR" ] || reject "（沒有指令，或 HERDR 路徑不對）"

# 1) 字元白名單。
#
# app 送出的指令是「每個 argv 各自用單引號包起來、以空白相接」，所以合法字元
# 只有：英數、空白、單引號、冒號（pane id 的 w1:p4）、斜線、點、底線、減號。
#
# 這一步是整份腳本的核心防線 —— 把 ; | & $ ` \ 換行 () <> 全部排除之後，
# 後面那個 eval 就沒有辦法被串接成第二個指令。
case "$cmd" in
	*[!A-Za-z0-9\ \':/._-]*) reject "$cmd" ;;
esac

# 2) 必須是對 herdr 執行檔本身的呼叫（含前後單引號與一個空白）。
#
# 不接受不帶引號的形式：那不是這個 app 會送出的東西，放行只會擴大表面。
case "$cmd" in
	"'$HERDR' "*) : ;;
	*) reject "$cmd" ;;
esac

# 3) 只放行 app 真的會用到的兩個子指令。
#
# 少了這一步的話，攻擊者仍然可以呼叫 herdr 的任何子指令 —— 包括會改動你
# workspace 的那些（pane close、workspace close、server stop…）。
case "$cmd" in
	"'$HERDR' 'api' 'snapshot'") : ;;
	"'$HERDR' 'terminal' 'session' 'control' "*) : ;;
	*) reject "$cmd" ;;
esac

# 4) 通過三道檢查之後**不要**走 `sh -c "$cmd"`。
#
# 白名單成立時 `sh -c` 也是安全的（沒有任何能串接指令的字元），但那是
# 「靠白名單沒有破洞」的安全。改成用 eval 把單引號解開成位置參數、再直接
# exec 執行檔，shell 從頭到尾都不會把使用者的字串當成程式來解析 ——
# 多一層，不是取代前面三道。
#
# 這裡的 eval 只作用在已經通過白名單的字串上，而且立刻被 set -- 消耗掉。
eval "set -- $cmd"

# 第一個位置參數必須就是 herdr 本身（前面 case 已經比對過前綴，
# 這裡是解析之後再確認一次，防「引號拼接讓 argv 邊界跟字串前綴不一致」）。
[ "$1" = "$HERDR" ] || reject "$cmd"
shift

exec "$HERDR" "$@"
