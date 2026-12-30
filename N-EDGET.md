# 关于 n-edget

`n-edget` 是 [cmliu/edgetunnel](https://github.com/cmliu/edgetunnel) 的**镜像 + 多账号自动部署**私有仓库。

它不是 GitHub 意义上的 fork —— GitHub API 查得 `"fork": false`，是一份由 Actions 维护的上游副本。
仓库自己维护的东西只有三处：`.github/workflows/n-edget.yml`、`N-EDGET.md`、`presets/`、`scripts/`。
其余文件（`_worker.js` / `README.md` / `CHANGELOG` / `LICENSE` / `wrangler.toml`）**一律以上游为准**。

---

## 一、它每天做什么

`.github/workflows/n-edget.yml`，每天 02:00（UTC）跑一次，也可手动触发：

```
sync  ──►  plan  ──►  deploy × N  ──►  write-kv
```

1. **sync** — 拉上游 `cmliu/edgetunnel@main`，把 `main` 硬对齐到上游，再落回本仓库自有文件，提交并推送。
2. **plan** — 按 `CF_ACCOUNT_IDS` 里的账号数量动态生成部署矩阵（`sd00` / `sd01` …），不再写死 11 个。
3. **deploy** — 每个账号部署一个 Pages 项目，随后用 CF API 注入环境变量；`sd00` 额外绑定 KV。
4. **write-kv** — 把 `EDT_ADD_TXT` 写进 KV 的 `ADD.txt`，即后台的「自定义优选 IP」。

### 仓库所需的 Secrets

| Secret | 必填 | 说明 |
| --- | --- | --- |
| `CF_ACCOUNT_IDS` | ✅ | CF 账号 ID 列表，逗号/分号/换行分隔。**个数决定部署多少个 Pages 项目** |
| `CF_TOKENS` | ✅ | 与上面一一对应的 API Token；**也可只填 1 个**，表示所有账号复用同一个 token |
| `EDT_ADMIN` | ✅ | 后台登录密码（注入为 `ADMIN`） |
| `EDT_UUID` | ✅ | 固定 UUID，必须是 UUIDv4 |
| `EDT_KEY` | ✅ | 快速订阅路径密钥 |
| `EDT_PROXYIP` | ⬜ | 全局反代 IP |
| `EDT_HOST` | ⬜ | 主节点 HOST，只注入到 `sd00` |
| `EDT_KV_NAMESPACE_ID` | ⬜ | KV 命名空间 ID，只绑定到 `sd00`；为空则跳过 write-kv |
| `EDT_ADD_TXT` | ⬜ | 自定义优选 IP 清单内容；**为空则跳过，不会把 KV 里的 ADD.txt 清掉** |

---

## 二、这次改掉了什么（都是实测确认的问题，不是顺手"优化"）

### 1. `main` 卡在 2026-08-12，漏了上游 4 个版本

同步前本仓库 `_worker.js` 里的版本串是 `2026-08-11 14:45:22`，上游已到 `2026-09-22 20:01:17`。
中间丢了：

| 上游日期 | 内容 | 性质 |
| --- | --- | --- |
| 2026-09-04 | 上游请求客户端证书时 **HTTPS 代理握手失败**，现回送空证书 | **真 bug 修复** |
| 2026-09-05 | 节点链接新增 `ALPN` 字段 | 新特性 |
| 2026-09-07 | 订阅转换「展开规则全文」选项 | 新特性 |
| 2026-09-22 | 汇聚订阅统一 User-Agent | 修复 |

现已对齐到上游 `af4f983`。

### 2. `.github/workflows/sync.yml` 是一份永远不执行的死代码

```
fork: false                                  ← GitHub API 查证的仓库属性
if: ${{ github.event.repository.fork }}      ← 该 job 的触发条件
```
两者相抵，这个 job 从创建到现在**一次都没跑过**。而且它用的还是上游两个月前就修掉的版本：
`8e696b5` 之后 upstream 连打两个补丁（`809159a` 补 `fetch-depth: 0`，`c2de651` 补 `ref: main`），
本仓库一份都没合。

处理方式：由新流水线在每次 sync 后**恒定删除**该文件，避免两份同步逻辑抢写 `main`
（更要紧的是——上游那份在「内容与上游一致」分支里会 `git reset --hard upstream/main`，
那会直接把本仓库自有文件清光）。

### 3. 旧 `sync-deploy.yml` 会静默失败，还会悄悄吃掉本地改动

```yaml
git merge upstream/main --allow-unrelated-histories -X theirs ... || true
git push origin main
```

三个问题叠在一起：

- `|| true` 让合并失败**无声通过**，紧接着照旧 `git push`，后续部署用的是没合并成功的代码；
- `-X theirs` 在冲突时站上游，本地任何改动会被吞掉且不留痕；
- 「安静地什么都不做」和「成功了」在 Actions 日志里长得一模一样，无法区分。

**新方案彻底不用 merge**：`git reset --hard FETCH_HEAD` 硬对齐 + 落回自有文件。
结果可预期，不存在冲突，也不会堆积无意义的 merge commit（这正是上游 `809159a` 想解决的问题）。

### 4. 生成的临时 `wrangler.toml` 丢了关键字段

旧流水线写的是：

```toml
name = "placeholder"
pages_build_output_dir = "."
compatibility_date = "2025-11-04"
```

而仓库自带的那份 `wrangler.toml` 里有 `main = "_worker.js"` 和 **`keep_vars = true`**。
`keep_vars` 丢掉意味着每次部署会让 CF 清掉未在本次 PATCH 里声明的环境变量 ——
你在面板上手工加的 `URL` / `GO2SOCKS5` / `DEBUG` / `BEST_SUB` / `PRELOAD_RACE_DIAL` 等会被抹掉。
现已把两行都写回来。

### 5. Secrets 明文拼 JSON

```bash
-d "{\"deployment_configs\":{... \"ADMIN\":{\"value\":\"$EDT_ADMIN\" ...}"
```
任意一个 secret 里含 `"` 或 `\` 就会破坏 JSON 结构，注入当场失败，而外面只 `grep success` ——
grep 不到也是静默通过。现在改用 `jq -n --arg` 构造，并对 API 响应做 `jq -e '.success == true'` 断言。

### 6. 账号/token 数量对不上时静默部署失败

旧代码 `cut -d',' -f$POS` 取不到就拿到空字符串，再拿空 token 去调 CF API。
现在在 `plan` 阶段校验：账号为空直接报错；token 数量必须等于账号数量**或**为 1（复用）；
`deploy` 阶段取不到凭据立即 fail，而不是带着空值往下跑。

### 7. 补 `concurrency` 与自触发拦截

原来 push 触发 + 02:00 定时可能重叠，并发跑 11 个 Pages 项目会互相覆盖。
现在加了 `concurrency: group: n-edget-pipeline`（`cancel-in-progress: false`，不打断进行中的部署），
并显式拦截由上一次流水线自己 push 触发的运行，避免套娃。

---

## 三、改仓库的正确姿势

> ⚠️ **`main` 会被 force-push。** 不要直接在 GitHub 网页端改 `_worker.js` 这类上游拥有的文件，
> 改动会在下一次同步时被抹掉，且不在 `-X theirs` 之类的事后解释范围内。

- 想加本仓库自己的东西 → 放进 `presets/` 或 `scripts/`，**同时把路径登记进
  `.github/workflows/n-edget.yml` 的 `env.SELF_PATHS`**，否则会在对齐上游时消失。
- 想改 `_worker.js` 本身 → 去上游提 issue/PR，这里不接受分歧。
- 本地若 clone 过 `main`，它会经常被强推重置：`git reset --hard origin/main` 即可，不要 `pull`。

---

## 四、bestcf.pages.dev 与 edgetunnel 的关系

[bestcf.pages.dev](https://bestcf.pages.dev) 是 EDT 生态的导航站，本身不是工具，不产数据，
它做的是聚合**别人维护的优选 IP / 优选域名清单**。这些清单的格式是：

```
162.159.198.1:8443#▼ 精选域名 迷你版 | 优选网BestCF.pages.dev
```

正好就是 edgetunnel 后台 `ADD.txt` 吃的 `地址:端口#备注` 格式（见 `_worker.js` 的
`请求优选API()`）。所以两边可以直接对接，见 `presets/`。

实测可用（2026-09-26 验证，均返回 200 且格式正确）：

| 端点 | 说明 |
| --- | --- |
| `https://bestcf.pages.dev/domain/mini.txt` | 精选域名迷你版 |
| `https://bestcf.pages.dev/vps789/top10.txt` | VPS789 半小时更新 TOP10 |
| `https://bestcf.pages.dev/domain/Domain-Asia.txt` | 亚洲域名 |
| `https://090227.pages.dev/bestcf?isp=all&ips=20` | CM 三网随机优选，支持 `isp=ct/cu/cmcc` |

本站反复强调的一点值得照做：**ProxyIP 不建议当优选 IP 用**。要用反代走 `PROXYIP` 环境变量
或路径 `/proxyip=xxx`，那是另一条链路，别混进 ADD.txt。

---

## 五、免责声明

沿用上游立场：本项目仅用于教育、科研与个人安全测试，使用时须遵守所在地区法律，
测试完成后请自行删除部署。

<!-- sync trigger 2026-12-30 retry3 -->
