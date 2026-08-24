# 安全性

[English](SECURITY.md) ｜ [**繁體中文**](SECURITY.zh-TW.md)

這是一個**個人實驗性質的 MVP**，沒有經過安全稽核。

使用它代表你要把一把**能登入自己 Mac 的 SSH 私鑰**放進 iPhone。
決定要不要用之前，請先讀 [README 的安全性一節](README.zh-TW.md#安全性) ——
那裡列出了目前的保護措施、**三個已知弱點**，以及一個投報率很高的加固做法
（用 `authorized_keys` 的 forced command 把那把金鑰限制成「只能操作 herdr」）。

## 回報問題

發現弱點請開 issue。

**不要在 issue、PR、討論串或任何截圖裡貼出：**

- 私鑰內容（任何 `-----BEGIN ... PRIVATE KEY-----` 開頭的東西）
- 你的主機名稱、Tailscale 位址或 tailnet 名稱
- host key 指紋
- 含有 agent 畫面內容的截圖 —— 那上面通常有你的專案路徑與工作內容

描述問題時用 `example.ts.net`、`w1:p1` 這種佔位符就夠了。

## 這個專案的安全邊界

**在範圍內**（回報這些）：

- app 洩漏私鑰的路徑（log、錯誤訊息、備份、截圖、剪貼簿）
- host key 釘選（TOFU）可以被繞過的情況
- `tools/herdr-only-shell.sh` 的繞過方式
- 任何讓「拿到手機」升級成「拿到 Mac 的 shell」的路徑

**不在範圍內**：

- herdr 本身的問題 —— 請回報到 [herdr](https://herdr.dev)
- SwiftTerm、swift-nio-ssh 的問題 —— 請回報給上游
- 「越獄裝置上可以讀 Keychain」—— 這個 README 已經寫明了，是已知且刻意接受的限制
- 「拿到金鑰的人可以操作 herdr」—— 這是設計上的功能，加固腳本把它降級到這個程度就是預期結果
