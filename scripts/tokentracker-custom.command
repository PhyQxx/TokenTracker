#!/usr/bin/env zsh
set -uo pipefail

# ─────────────────────────────────────────────────────────────────────────────
# tokentracker-custom.command — TokenTracker Custom 本地源码启动器
#
# 机制与 Cove.app 的 sync-and-run.command 完全同构：
#   1. 检查本地仓库与分支状态（脏树跳过拉取，干净树自动合并官方 main）
#   2. 构建前端产物（vite build；TokenTracker 本身是 Node 直跑源码，无需编译）
#   3. 原子重启本地 serve（~ :7680），日志写入 ~/.tokentracker/custom-serve.log
#   4. 打开 dashboard
#
# 安装方式见 scripts/TokenTracker-Custom.app 说明（壳只是 open -a Terminal 本文件，
# 指向仓库内路径，因此 git pull 更新本文件后无需重装）。
#
# 与官方 TokenTracker.app 的关系：两者共用 ~/.tokentracker 数据目录与 :7680 端口，
# 本脚本会先停掉已在跑的 tracker serve（含官方 app 内嵌 server），再以本地源码接管。
# ─────────────────────────────────────────────────────────────────────────────

REPO_DIR="/Users/peihaoyu/PHY/TokenTracker"
OFFICIAL_REMOTE="upstream"
OFFICIAL_BRANCH="main"
SERVE_PORT="7680"
SERVE_LOG="$HOME/.tokentracker/custom-serve.log"
# 统一 zsh 语义（read -k 等）：bash/dash 误调用时原地重执行
if [ -z "${ZSH_VERSION:-}" ]; then
  exec zsh "$0" "$@"
fi
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
# 变量名紧邻全角字符时，zsh 在非 UTF-8 locale 下会误吞多字节首字节；锁定 locale 兜底
export LANG="${LANG:-en_US.UTF-8}" LC_ALL="${LC_ALL:-en_US.UTF-8}"

pause_on_error() {
  echo ""
  echo "按任意键关闭，或按 Ctrl+C 留在终端手动排查..."
  if [ -n "${ZSH_VERSION:-}" ]; then
    read -k 1 -s || true
  else
    read -r -n 1 -s || true
  fi
  exit 1
}

echo "=========================================="
echo "  TokenTracker Custom — 同步官方代码并源码启动"
echo "=========================================="

if [[ ! -d "$REPO_DIR/.git" ]]; then
  echo "❌ 找不到仓库目录：$REPO_DIR"
  pause_on_error
fi

cd "$REPO_DIR" || pause_on_error

BRANCH="$(git rev-parse --abbrev-ref HEAD 2>/dev/null || true)"
if [[ -z "$BRANCH" || "$BRANCH" == "HEAD" ]]; then
  echo "❌ 当前处于游离 HEAD 状态，请先切换到目标分支（如 my-custom）再启动。"
  pause_on_error
fi

echo "📂 仓库目录：$REPO_DIR"
echo "🌿 当前分支：$BRANCH"

# 1. 检测本地未提交改动（忽略编辑器与本地工具目录）
DIRTY_STATUS="$(git status --porcelain --untracked-files=all -- \
  ':(exclude).idea' ':(exclude).openidea' ':(exclude).v2c' ':(exclude).video_agent' ':(exclude).DS_Store')"

if [[ -n "$DIRTY_STATUS" ]]; then
  echo ""
  echo "⚠️  检测到未提交的本地改动，跳过拉取官方更新，直接以当前源码启动："
  echo "$DIRTY_STATUS" | head -n 10
  COUNT="$(echo "$DIRTY_STATUS" | wc -l | tr -d ' ')"
  if (( COUNT > 10 )); then
    echo "   ... 共 ${COUNT} 项改动"
  fi
else
  if git remote get-url "$OFFICIAL_REMOTE" >/dev/null 2>&1; then
    echo ""
    echo "🔄 正在拉取官方最新代码 (${OFFICIAL_REMOTE}/${OFFICIAL_BRANCH})..."
    if git fetch "$OFFICIAL_REMOTE" "$OFFICIAL_BRANCH"; then
      BEHIND="$(git rev-list --count "HEAD..${OFFICIAL_REMOTE}/${OFFICIAL_BRANCH}" 2>/dev/null || echo 0)"
      if [[ "$BEHIND" == "0" ]]; then
        echo "✅ 当前分支已包含最新官方代码。"
      else
        echo "🔀 发现 ${BEHIND} 个官方新提交，正在合并到 ${BRANCH}..."
        if ! git merge --no-edit "${OFFICIAL_REMOTE}/${OFFICIAL_BRANCH}"; then
          echo ""
          echo "❌ 合并 ${OFFICIAL_REMOTE}/${OFFICIAL_BRANCH} 时发生冲突，已暂停启动。"
          echo "👉 请解决冲突后提交（或 git merge --abort 取消合并），再重新启动 TokenTracker Custom。"
          echo ""
          exec zsh -l
        fi
        echo "✅ 已成功合入最新官方代码。"
      fi
    else
      echo "⚠️  拉取 ${OFFICIAL_REMOTE} 失败（可能是网络问题），将继续使用本地源码启动。"
    fi
  else
    echo "⚠️  未配置 ${OFFICIAL_REMOTE} 远程仓库，跳过拉取，直接以当前源码启动。"
  fi
fi

# 2. 依赖与前端产物（dashboard 是唯一需要"构建"的部分）
echo ""
if [[ ! -d "$REPO_DIR/node_modules" ]]; then
  echo "📥 首次运行：安装 CLI 依赖..."
  npm ci --omit=dev --no-audit --no-fund || pause_on_error
fi
if [[ ! -d "$REPO_DIR/dashboard/node_modules" ]]; then
  echo "📥 首次运行：安装 dashboard 依赖..."
  npm ci --prefix dashboard --no-audit --no-fund || pause_on_error
fi

echo "🔨 正在构建 dashboard（vite build）..."
if ! npm run dashboard:build >/tmp/tt-custom-dashboard-build.log 2>&1; then
  echo "❌ dashboard 构建失败，最近 30 行日志："
  tail -n 30 /tmp/tt-custom-dashboard-build.log
  pause_on_error
fi
echo "✅ dashboard 构建完成。"

# 3. 原子重启本地 serve（先停官方 app——其内嵌 server 会抢占 :7680 并覆盖本地源码数据）
echo ""
echo "🛑 正在停止官方 TokenTracker.app 与旧实例..."
pkill -TERM -f "/Applications/TokenTracker.app/Contents/MacOS/TokenTracker$" 2>/dev/null || true
pkill -TERM -f "TokenTracker-Custom-Runtime.app/Contents/MacOS/TokenTracker$" 2>/dev/null || true
pkill -TERM -f "bin/tracker.js serve" 2>/dev/null || true
for _ in {1..40}; do
  pgrep -f "bin/tracker.js serve" >/dev/null 2>&1 || break
  sleep 0.1
done
# 若 :7680 仍有 LISTEN 进程（非 tracker 的进程），按 Cove 同款策略报错暂停而非误杀。
# 注意 lsof 裸端口会匹配到浏览器等客户端连接（Chrome 会保持对 localhost 的连接池），
# 必须用 -sTCP:LISTEN 只看监听方。
if lsof -tiTCP:"${SERVE_PORT}" -sTCP:LISTEN >/dev/null 2>&1; then
  echo "❌ 端口 ${SERVE_PORT} 被其他进程监听（$(lsof -tiTCP:${SERVE_PORT} -sTCP:LISTEN | head -1)），请手动处理后重试。"
  pause_on_error
fi

mkdir -p "$(dirname "$SERVE_LOG")"
COMMIT_SHORT="$(git rev-parse --short HEAD)"
echo "🚀 正在使用本地源码启动 TokenTracker Custom (${BRANCH}@${COMMIT_SHORT})..."
nohup node "$REPO_DIR/bin/tracker.js" serve >> "$SERVE_LOG" 2>&1 &
disown

for _ in {1..60}; do
  if curl -sf -o /dev/null "http://localhost:${SERVE_PORT}/"; then
    break
  fi
  sleep 0.5
done
if ! curl -sf -o /dev/null "http://localhost:${SERVE_PORT}/"; then
  echo "❌ serve 未能在 ${SERVE_PORT} 端口就绪，最近 30 行日志："
  tail -n 30 "$SERVE_LOG"
  pause_on_error
fi

echo "✅ serve 已就绪（日志：${SERVE_LOG}）"

# 4. 打开原生壳（官方 app 的剥离副本：菜单栏图标 + 原生窗口保留，
#    内嵌 server 已剥离 → ServerManager 走 externalProcess 分支复用我们的 serve）。
#    壳缺失时自愈重建（官方 app 更新后重跑启动器即刷新壳底座）。
RUNTIME_DIR="$HOME/Library/Caches/tokentracker-custom"
RUNTIME_APP="$RUNTIME_DIR/TokenTracker-Custom-Runtime.app"
OFFICIAL_APP="/Applications/TokenTracker.app"

if [[ ! -d "$RUNTIME_APP" && -d "$OFFICIAL_APP" ]]; then
  echo "🧩 首次运行：从官方 app 派生原生壳（剥离内嵌 server）..."
  mkdir -p "$RUNTIME_DIR"
  cp -R "$OFFICIAL_APP" "$RUNTIME_APP"
  rm -rf "$RUNTIME_APP/Contents/Resources/EmbeddedServer" "$RUNTIME_APP/Contents/PlugIns"
  plutil -replace CFBundleIdentifier -string "com.tokentracker.bar.custom" "$RUNTIME_APP/Contents/Info.plist"
  plutil -replace CFBundleDisplayName -string "TokenTracker Custom" "$RUNTIME_APP/Contents/Info.plist"
  plutil -replace CFBundleName -string "TokenTracker Custom" "$RUNTIME_APP/Contents/Info.plist"
  codesign --force --timestamp=none --sign - \
    --entitlements "$REPO_DIR/TokenTrackerBar/TokenTrackerBar/TokenTrackerBar.entitlements" \
    "$RUNTIME_APP" >/dev/null 2>&1 || true
fi

if [[ -d "$RUNTIME_APP" ]]; then
  /usr/bin/open -n "$RUNTIME_APP"
  echo "✅ TokenTracker Custom（原生壳，菜单栏图标 + 独立窗口）已启动，数据来自本地源码 server。"
  echo "⚠️  壳内出现的更新提示请勿点击——那是官方发布包，会覆盖你的定制。"
else
  echo "⚠️  未找到官方 /Applications/TokenTracker.app，退化为浏览器打开。"
  open "http://localhost:${SERVE_PORT}/"
  echo "🌐 Dashboard 已在浏览器打开。"
fi
echo "✅ 启动完成！（可直接关闭此终端窗口）"
sleep 1
