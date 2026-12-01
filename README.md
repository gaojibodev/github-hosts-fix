# github-hosts-fix

国内网络下 `github.com` 整段打不开时，把 hosts 里的 `github.com` 钉到一个**真的能完成 TLS 握手并返回 HTTP 200** 的 GitHub 边缘 IP，写完之后自己再验一遍。

不是代理，不改系统网络设置，只在 hosts 里加四行，删掉就恢复原样。

## 症状

- 浏览器打开 github.com 一直转圈，最后超时
- `git push` / `git clone` 报 `Failed to connect to github.com port 443` 或 `Could not read from remote repository`
- 偶尔能打开，但页面样式全崩、头像和 JS 加载不出来
- 过一会儿又自己好了，过一会儿又不行

## 为什么会这样

`github.com` 在国内解析到的几个边缘 IP 经常被墙或黑洞，而且同一个 IP 的表现会变：

- **TCP 能连上，TLS 握手卡死**——只测端口会发现"通"，实际浏览器用不了
- **昨天 78ms 的 IP，今天完全不通**——边缘节点本身在抖
- 所以"钉一个 IP"能救急，但钉错了等于没修

这就是为什么只测 TCP 端口的修复脚本经常"跑完还是打不开"。

## 它怎么选

1. **先看现状**：当前 hosts 里钉的地址还能用吗？能用就直接退出，一个字都不改
2. **收集候选**：向 `223.5.5.5`、`119.29.29.29` 查 DNS，再加上内置的 GitHub 边缘 IP 池
3. **真实验证**：每个候选都做 TLS 握手 + `GET / HTTP/1.1`（SNI = github.com），只有拿到 `HTTP 200` 才算可用，单次超时 9 秒
4. **复测**：第一轮有回应的全部再测一次，两次都通才算稳定候选
5. **兜底一轮**：如果一个候选都没能连续两次通过，再全量测一轮——链路抖动时常常只有零星 IP 偶尔能通，用它们也比完全放弃好
6. **写入后用系统栈复核**：`Invoke-WebRequest` 走的就是浏览器这条链路（系统解析 + 系统 TLS），不通过就换下一个候选
7. **全都失败**：先试着把固定移除、看裸 DNS 能不能通；DNS 也不行就把原来的固定恢复回去，并说明是整条链路断流

## 用法

双击 **`fix-github.cmd`**（会自动申请管理员权限）。

命令行：

```powershell
# 只探测，不改 hosts
powershell -NoProfile -ExecutionPolicy Bypass -File fix-github.ps1 -DryRun

# 强制重新选路（即使当前 IP 还活着）
powershell -NoProfile -ExecutionPolicy Bypass -File fix-github.ps1 -Force

# 指定一个 IP
powershell -NoProfile -ExecutionPolicy Bypass -File fix-github.ps1 -Ip 20.205.243.166
```

结束时打印的最后一句话就是结论：

```
done: github.com -> 20.205.243.166 (254 ms, http 200). Reload the browser page.
```

进度和每一步的探测结果写在同目录的 `fix-github.log`。

## 它改了什么

hosts（`C:\Windows\System32\drivers\etc\hosts`）末尾加一个块，其它行一律不动：

```
# >>> DSH-GITHUB-FIX >>>
20.205.243.166 github.com
20.205.243.166 www.github.com
# <<< DSH-GITHUB-FIX <<<
```

改完会执行 `ipconfig /flushdns`。

**恢复原状**：删掉这四行，再 `ipconfig /flushdns`，或者直接跑一次 `fix-github.ps1` 让它重新选（块是整体替换的，不会叠加）。

## 要求

- Windows（用 hosts、`ipconfig`、`Resolve-DnsName`）
- 管理员权限（改 hosts 需要）
- Node.js（探测脚本用 `node:tls`；脚本会依次找 PATH、DSH 运行时、Program Files）

## 已知限制

- 只处理 `github.com` 与 `www.github.com`。`codeload.github.com`、`assets`、`avatars`、`raw.githubusercontent.com` 这些子域不动，所以大文件下载、图片或 Release 资源仍可能慢
- 整条链路都断流时（所有候选 IP 都不通）无能为力，脚本会返回失败并移除固定
- 候选池是写死的，GitHub 换边缘 IP 段后需要手工补
- 改的是全局 hosts，机器上所有程序都会走这个 IP
- **如果你本来就在用代理/VPN，优先用代理**，这个方法只是没代理时的救急

## License

MIT
