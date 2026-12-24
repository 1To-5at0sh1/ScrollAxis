#!/usr/bin/env bash
set -euo pipefail

# Local-Only Native Build, Code-Sign & GitHub Release Publisher for ScrollAxis.
# - Compiles & signs 100% locally on your Apple Silicon Mac (ZERO GitHub Actions cloud VMs).
# - Automatically creates or updates https://github.com/1To-5at0sh1/ScrollAxis with bilingual Description & Topics.
# - Commits clean source tree (excluding build/, dist/, and private keys), tags v<VERSION>, pushes main + tag,
#   and uploads the locally compiled & signed .dmg + .zip + SHA256SUMS.txt directly to GitHub Releases.

VERSION="${1:-1.0.0}"
BUILD_NUM="${BUILD_NUM:-102}"
REPO="${GITHUB_REPO:-1To-5at0sh1/ScrollAxis}"
TAG="v${VERSION}"

REPO_DESCRIPTION="Native arm64 macOS dual-engine scroll decoupler (macOS 14–27.3+) — keep Trackpad Natural Scrolling & Mouse Classic Wheel with ZERO CGEventTap ('Accessing Keyboard and Mouse' free), plus optional 120Hz thumb side-wheel Pro engine | macOS 原生触控板与外接鼠标独立滚轮双引擎"

echo "==> [1/6] Checking git & GitHub CLI (gh) authentication..."
command -v git >/dev/null 2>&1 || { echo "Error: git not found." >&2; exit 1; }
command -v gh >/dev/null 2>&1 || { echo "Error: GitHub CLI (gh) not found. Install via 'brew install gh'." >&2; exit 1; }
gh auth status >/dev/null 2>&1 || { echo "Error: gh is not logged in. Run 'gh auth login' first." >&2; exit 1; }

echo "==> [2/6] Building, signing & verifying ScrollAxis ${TAG} (build ${BUILD_NUM}) locally (arm64 native, zero cloud VM)..."
make clean
make build VERSION="${VERSION}" BUILD_NUM="${BUILD_NUM}"
make verify

echo "==> [3/6] Packaging locally signed DMG installer & OTA ZIP archive..."
chmod +x scripts/build-dmg.sh
VERSION="${VERSION}" BUILD_NUM="${BUILD_NUM}" ./scripts/build-dmg.sh --skip-build

ZIP_FILE="dist/ScrollAxis-v${VERSION}-macos-arm64.zip"
DMG_FILE="dist/ScrollAxis-v${VERSION}-macos-arm64.dmg"
SUMS_FILE="dist/SHA256SUMS.txt"

for f in "${ZIP_FILE}" "${DMG_FILE}" "${SUMS_FILE}"; do
    [[ -s "${f}" ]] || { echo "Error: Expected release artifact missing: ${f}" >&2; exit 1; }
done

echo "==> [4/6] Installing ScrollAxis ${TAG} locally on this Mac..."
make install VERSION="${VERSION}" BUILD_NUM="${BUILD_NUM}"

echo "==> [5/6] Syncing clean Git repository & metadata to https://github.com/${REPO} ..."
rm -rf .github
if [[ ! -d ".git" ]]; then
    git init -b main
fi

CURRENT_BRANCH="$(git symbolic-ref --short HEAD 2>/dev/null || echo "main")"
if [[ "${CURRENT_BRANCH}" != "main" ]]; then
    git branch -M main
fi

git add -A
if ! git diff --cached --quiet; then
    git commit -m "Release ScrollAxis ${TAG} (build ${BUILD_NUM}, macOS arm64 dual-engine scroll decoupler)"
fi

git tag -f "${TAG}"

gh auth setup-git >/dev/null 2>&1 || true

if gh repo view "${REPO}" >/dev/null 2>&1; then
    GIT_PROTO="$(gh config get git_protocol 2>/dev/null || echo "https")"
    if [[ "${GIT_PROTO}" == "ssh" ]]; then
        EXPECTED_URL="git@github.com:${REPO}.git"
    else
        EXPECTED_URL="https://github.com/${REPO}.git"
    fi
    if git remote get-url origin >/dev/null 2>&1; then
        git remote set-url origin "${EXPECTED_URL}"
    else
        git remote add origin "${EXPECTED_URL}"
    fi
    git push -u origin main || git push -u --force origin main
    git push -f origin "${TAG}"
else
    gh repo create "${REPO}" \
        --public \
        --description "${REPO_DESCRIPTION}" \
        --source=. \
        --remote=origin \
        --push
    git push -f origin "${TAG}"
fi

gh repo edit "${REPO}" \
    --description "${REPO_DESCRIPTION}" \
    --add-topic "macos" \
    --add-topic "apple-silicon" \
    --add-topic "mouse" \
    --add-topic "trackpad" \
    --add-topic "natural-scrolling" \
    --add-topic "smooth-scrolling" \
    --add-topic "scroll-wheel" \
    --add-topic "system-settings" \
    --add-topic "swift" \
    --add-topic "objective-c" >/dev/null 2>&1 || true

echo "==> [6/6] Uploading locally compiled & signed Release ${TAG} to GitHub Releases..."
NOTES_FILE="$(mktemp)"
trap 'rm -f "${NOTES_FILE}"' EXIT

cat > "${NOTES_FILE}" <<EOF
## ScrollAxis ${TAG} (Build ${BUILD_NUM}) — Native Apple Silicon (\`arm64\`) Release

**English** | **简体中文**

### ✨ Highlights (English)
- **Zero-Hook Touch-Sense Engine (Default — Zero \`"Accessing Keyboard and Mouse"\`)**: Decouples MacBook / Magic Trackpad **Natural Scrolling** from external Mouse **Classic Wheel Scrolling** via 120Hz capacitive trackpad contact sensing—using **zero \`CGEventTap\` hooks** and requiring **zero Accessibility or Input Monitoring permissions**, so macOS 27.3+ never displays \`"Accessing Keyboard and Mouse"\` for ScrollAxis.
- **Optional Pro Dual-Axis Hook Engine**: One-click switchable \`< 3μs\` \`scrollWheel\` engine unlocking per-device \`0.25x–5.0x\` thumb side-wheel amplification, \`120Hz\` sub-pixel smooth glide, Bluetooth + 2.4G multi-mode profile linking, and **Smart \`Shift + Main Wheel\` Split** (optimized for Rapoo MT750PRO, Logitech MX Master, Keychron M6, etc.).
- **Zero Native Feel Degradation & Zero Driver Conflict**: Pointer acceleration curve, polling rate, clicks, and side buttons stay 100% stock in kernel; coexists cleanly with Logi Options+, Mos, LinearMouse, SteerMouse, and BetterMouse.
- **System Settings Seat + 120Hz Native Control Center + In-App OTA**: Pure Objective-C \`.prefPane\` seat inside **System Settings** (zero Dock icon, zero menu-bar clutter by default) with 1-click GitHub Releases OTA updates anchored to a persistent local code-signing certificate.

### ✨ 核心特性（简体中文）
- **零钩子触控感应引擎（默认开启 · 彻底无 \`Accessing Keyboard and Mouse\`）**：基于 120Hz 电容触控板手指接触检测实现「触控板自然滚动 + 外接鼠标传统滚轮」毫秒级无缝解耦，**完全不挂载任何 \`CGEventTap\` 键鼠钩子、无需辅助功能或输入监控权限**，因此在 macOS 27.3+ 顶部菜单栏或蓝色胶囊中彻底不会出现 ScrollAxis。
- **可选双轴增强钩子引擎**：一键切换微秒级（\`< 3μs\`）双轴引擎，支持雷柏 MT750PRO、罗技 MX Master 等拇指侧滚轮 \`0.25x ~ 5.0x\` 倍率放大、\`120Hz\` 像素级阻尼平滑、蓝牙 / 2.4G 多模通道关联及 \`Shift + 主滚轮\` 智能分流。
- **零原厂手感破坏 & 跨驱动零冲突**：光标轨迹、回报率、左右键与前进/后退侧键 100% 原生直通，与 Logi Options+、Mos、LinearMouse、SteerMouse、BetterMouse 零冲突共存。
- **进驻「系统设置」侧边栏 + 零 Dock 图标 + 内置一键 OTA 热更新**：纯 Objective-C 轻量级偏好设置面板席位，秒开 120Hz 原生控制台窗口，内置持久化本地证书签名锚定与 GitHub Releases 在线热更新。

### 📦 Installation / 安装说明
1. Download **\`ScrollAxis-v${VERSION}-macos-arm64.dmg\`**, open it, and drag **\`ScrollAxis.app\`** into **\`/Applications\`**.  
   下载 **\`ScrollAxis-v${VERSION}-macos-arm64.dmg\`**，双击挂载后将 **\`ScrollAxis.app\`** 拖入 **\`/Applications\`（应用程序）**。
2. *(First launch on open-source self-signed DMG / 首次打开自签名开源包如遇 Gatekeeper 提示)*:  
   \`\`\`bash
   xattr -cr /Applications/ScrollAxis.app && open -a /Applications/ScrollAxis.app
   \`\`\`
EOF

if gh release view "${TAG}" --repo "${REPO}" >/dev/null 2>&1; then
    gh release upload "${TAG}" "${DMG_FILE}" "${ZIP_FILE}" "${SUMS_FILE}" --clobber --repo "${REPO}"
    gh release edit "${TAG}" --repo "${REPO}" --title "ScrollAxis ${TAG}" --notes-file "${NOTES_FILE}"
else
    gh release create "${TAG}" "${DMG_FILE}" "${ZIP_FILE}" "${SUMS_FILE}" \
        --repo "${REPO}" \
        --title "ScrollAxis ${TAG}" \
        --notes-file "${NOTES_FILE}"
fi

echo ""
echo "=================================================================="
echo "✓ ScrollAxis ${TAG} (Build ${BUILD_NUM}) built locally & published!"
echo "  Repository : https://github.com/${REPO}"
echo "  Release    : https://github.com/${REPO}/releases/tag/${TAG}"
echo "=================================================================="
