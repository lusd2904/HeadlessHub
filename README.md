# GhostDeck（HeadlessHub）

**GhostDeck**（仓库标识 `HeadlessHub`）是 macOS 原生多开隔离浏览器客户端，默认内置原生 **WebKit（WKWebView）多开引擎**——全部浏览器页面直接内嵌在客户端窗口内运行，支持**单页沉浸浏览**（每实例限定单页、隐藏冗余地址栏与标签栏）、**同屏多开**与每个实例独立的 Cookie / 本地存储 / 代理配置，创建实例默认打开 `https://hark.com`，**零外部浏览器弹窗**；同时完整保留外部 Chromium（桌面窗口 / 无头 CDP）引擎与本机 Docker 无头节点。

## 核心功能

- 自动探测本机浏览器，支持配置自定义引擎路径。
- **单页纯净工作台**：限制每个实例仅打开一个网页，默认隐藏多标签栏与地址栏（按 `⌥⌘I` 可按需展开信息与调试栏），让页面空间最大化。
- **默认直达 `hark.com`**：新建与批量创建实例默认初始网址为 `https://hark.com`。
- 保存独立配置与分组，为每个实例设置启动页面、视口、代理、UA 和额外参数。
- 自动分配调试端口，支持持久化用户数据与退出后清理的临时数据目录。
- **登录态持久化与会话 Cookie 保护**：持久化实例独立存储 Cookie、LocalStorage 与 IndexedDB，并自动保存/恢复会话级 Cookie。
- **虚拟机式挂起与自动恢复**：支持手动挂起释放内存、关闭窗口最小化常驻菜单栏、退出软件保存全部打开的页面状态并在下次打开时自动恢复；外部 Chrome/Edge 支持后台保持运行并在重启客户端后无感重连。
- **全引擎本地文件下载**：内置 WebKit、本地 Chromium（CDP）与 Docker 节点下载均支持直接保存至本机下载目录（可在设置中自定义路径并按实例分目录整理），工具栏右上角实时展示进度并支持在 Finder 中定位。
- 启停多个实例，查看进程状态、日志与资源指标；支持通过 `⌘R` 刷新、`⌘[` 后退、`⌘]` 前进。
- 通过 CDP 执行 JavaScript、导航与截图。

## 环境与浏览器

- macOS 14 或更新版本。
- Swift 6 工具链；安装 Xcode 或 Xcode Command Line Tools。
- 本机至少安装一个 Chromium 系浏览器引擎。

支持 Chrome Headless Shell、Google Chrome for Testing、Google Chrome、Microsoft Edge、Brave 和 Chromium，以及手动指定的兼容引擎。Chrome Headless Shell 本身为无头专用程序；其他引擎可通过配置选择无头或窗口模式。浏览器需自行安装，HeadlessHub 不附带浏览器二进制文件。

## 开发构建与启动

在仓库根目录执行：

~~~sh
swift build
swift run HeadlessHubApp
~~~

启动后选择探测到的引擎，创建配置，设置初始网址与数据目录模式，再启动实例。每个实例使用独立 PID、调试端口及用户数据目录。

## 原生自测

~~~sh
swift run HeadlessHubSelfTest
~~~

自测器使用中文报告，覆盖引擎探测、端口冲突规避、配置保存与读取、启动参数构造，以及两个真实无头浏览器并发启动后的 CDP 检查。端到端部分验证版本、页面标题、导航、PNG 截图、标签页管理、进程指标及退出清理。需要本机可探测到至少一个可用引擎；任一检查失败均以非 0 状态退出。

## 打包应用

~~~sh
./scripts/build-app.sh
open "dist/GhostDeck.app"
~~~

打包脚本执行 release 构建，生成全尺寸图标、标准应用目录与 Info.plist（保留 `com.headlesshub.app` Bundle ID 以延续已有数据存储），并完成本机 ad-hoc 签名和签名校验。产物位于 `dist/GhostDeck.app`。单独生成图标可执行：

~~~sh
swift scripts/generate-icon.swift /tmp/AppIcon.icns
~~~

## 通过 CDP 接入多个实例

先在 HeadlessHub 中启动两个实例，再将下例端口替换为各实例显示的实际端口。连接地址使用本机回环地址；示例只操作已有页面。安装相应 Node.js 包后，可保存为 .mjs 文件运行。

### Playwright

~~~sh
npm install playwright
~~~

~~~js
import { chromium } from "playwright";

const browsers = await Promise.all([
  chromium.connectOverCDP("http://127.0.0.1:9222"),
  chromium.connectOverCDP("http://127.0.0.1:9223"),
]);

try {
  await Promise.all(browsers.map(async (browser, index) => {
    const context = browser.contexts()[0];
    const page = context.pages()[0] ?? await context.newPage();
    console.log("实例", index + 1, await page.title());
    await page.screenshot({ path: "instance-" + (index + 1) + ".png" });
  }));
} finally {
  await Promise.all(browsers.map(browser => browser.close()));
}
~~~

### Puppeteer

~~~sh
npm install puppeteer-core
~~~

~~~js
import puppeteer from "puppeteer-core";

const browsers = await Promise.all([
  puppeteer.connect({ browserURL: "http://127.0.0.1:9222" }),
  puppeteer.connect({ browserURL: "http://127.0.0.1:9223" }),
]);

try {
  await Promise.all(browsers.map(async (browser, index) => {
    const pages = await browser.pages();
    const page = pages[0] ?? await browser.newPage();
    console.log("实例", index + 1, await page.title());
    await page.screenshot({ path: "instance-" + (index + 1) + ".png" });
  }));
} finally {
  browsers.forEach(browser => browser.disconnect());
}
~~~

以上示例结束后通过客户端断开外部连接，浏览器的启动与停止仍可在 HeadlessHub 中管理。

## 本机 Docker 部署指南

Docker Node 为独立的 Linux 多无头浏览器服务，附带简体中文 Web 控制台，也可通过 macOS 客户端的 Docker 节点入口或任意 CDP 客户端接入。Apple Silicon Mac 使用 Docker Desktop 的原生 linux/arm64 镜像；服务端基于本地可用的 node:20-alpine，使用 Alpine 系统 Chromium，无需安装任何 npm 依赖。首次构建安装系统浏览器与字体时需要访问 Alpine 软件源。

在仓库根目录执行：

~~~sh
docker compose up -d --build
~~~

打开 Web 控制台：<http://127.0.0.1:18787>。点击「新建实例」或「批量多开」，可一次创建 1–19 个独立浏览器；支持分组、初始网址、视口、启停、监控墙、页面点击与文本输入、JavaScript 控制台和实例日志。截图默认每 3 秒刷新，可关闭自动刷新。

| 用途 | 宿主机地址 / 路径 |
| --- | --- |
| Web 控制台与 REST API | http://127.0.0.1:18787 |
| 健康状态 | http://127.0.0.1:18787/api/health |
| 实例列表 | http://127.0.0.1:18787/api/instances |
| 独立实例 CDP 端口池 | 127.0.0.1:19222–19240 |
| 持久化配置 | ./docker-data/profiles.json |
| 独立浏览器用户数据 | ./docker-data/profiles/实例ID/ |

Compose 仅将控制端口和 CDP 端口发布到本机回环地址；同时最多运行 19 个实例。每个 CDP 外部端口由 Node 代理转发至容器内 Chromium 环回端口（外部端口 + 10000），HTTP JSON 和 WebSocket 都经过代理，返回的调试地址可直接从宿主机访问，无需访问容器 IP。实际分配的端口以 Web 控制台或实例列表中的 debugPort / cdpHttpUrl 为准。

容器重启后恢复配置，浏览器保持停止状态；按需从控制台或 API 启动即可恢复该实例的用户数据。删除实例会移除配置并停止浏览器，保留其数据目录。服务端日志保留每实例最近 500 条，进程退出后不持久化日志。

### macOS 客户端接入

在 macOS 客户端中添加 Docker 节点，服务地址填写 http://127.0.0.1:18787，再刷新实例列表。外部自动化工具连接每个实例的 CDP 地址，例如 http://127.0.0.1:19222；控制台支持一键复制地址和 Playwright 示例。原生浏览器的本地端口与 Docker 的 19222–19240 端口池应分开配置。

也可以从终端创建并启动实例：

~~~sh
curl -s http://127.0.0.1:18787/api/instances \
  -H 'Content-Type: application/json' \
  -d '{"name":"Docker 浏览器 1","group":"本机","initialURL":"https://example.com","viewport":{"width":1440,"height":900},"startImmediately":true}'
~~~

响应的 instance.cdpHttpUrl 是宿主机接入地址。批量创建使用 POST /api/instances/batch，传入 count（1–19）、namePrefix、startIndex 和同样的可选配置；响应包含所有实例及各自的 status / lastError，端口不足或启动失败可逐项查看。

### 宿主机 Playwright 接入

在宿主机的自动化项目中安装 playwright，并将下例连接地址替换为控制台显示的实例 CDP 地址：

~~~sh
npm install playwright
~~~

~~~js
import { chromium } from "playwright";

const browser = await chromium.connectOverCDP("http://127.0.0.1:19222");
try {
  const context = browser.contexts()[0];
  const page = context.pages()[0] ?? await context.newPage();
  await page.goto("https://example.com");
  console.log(await page.title());
  await page.screenshot({ path: "docker-browser.png" });
} finally {
  await browser.close();
}
~~~

实例启停和配置由 Docker Node 管理；通过 connectOverCDP 建立的外部连接结束后，可继续在控制台使用该实例。需要并发控制多个实例时，分别连接各自的 cdpHttpUrl。

### 运行维护与配置

~~~sh
docker compose ps
docker compose logs -f headlesshub
docker compose stop
docker compose down
~~~

默认服务端口为 PORT=18787，CDP_PORT_START=19222、CDP_PORT_END=19240，数据目录为 DATA_DIR=/data，浏览器路径为 CHROME_PATH=/usr/bin/chromium-browser。可在 Compose 的 environment 中覆盖；修改端口池时必须同步修改 ports 映射，内部端口为外部端口 + 10000，因此端口池上限为 55535，且需避开服务端口。Compose 已配置 1 GiB 共享内存、健康检查、自动重启与退出信号转发。停止容器会先关闭 CDP 代理连接，再终止浏览器进程；普通停止与删除容器均不会删除 ./docker-data 中的数据。
