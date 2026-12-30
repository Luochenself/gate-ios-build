# Windows 打包 IPA 说明（GateTrade）

**Windows 不能直接编译 iOS IPA**（必须有 macOS + Xcode）。

已在项目里配置 **GitHub Actions 云端 Mac 打包**，你在 Windows 上操作即可下载 IPA，再用全能签安装。

---

## 步骤（Windows 全程可操作）

### 1. 安装 Git

https://git-scm.com/download/win

### 2. 把项目推到 GitHub

最简单：双击运行 `push_github.bat`（会 commit + push，并提示下一步）。

或手动：

```powershell
cd "d:\000MY\Python\量化\ios计算器\GateTrade"
git init
git add .
git commit -m "add GateTrade iOS app"
```

在 GitHub 网页新建一个**空仓库**（例如 `GateTrade`），然后：

```powershell
git remote add origin https://github.com/你的用户名/GateTrade.git
git branch -M main
git push -u origin main
```

> 注意：请把 **`GateTrade` 文件夹本身**作为 Git 仓库根目录推送（里面已含 `.github/workflows`）。

### 3. 触发云端打包

打开 GitHub 仓库 → **Actions** → **Build iOS IPA** → **Run workflow**

或推送代码到 `main`/`master` 后自动触发。

### 4. 下载 IPA

Actions 跑完后（约 3~8 分钟）→ 进入该次运行 → **Artifacts** → 下载 `GateTrade-ipa.zip`

解压得到 **`GateTrade.ipa`**

### 5. 全能签安装

1. 把 IPA 传到 iPhone  
2. 全能签 → 导入 → 选证书签名 → 安装  

---

## 没有 GitHub？

| 方案 | 说明 |
|------|------|
| 借 Mac 5 分钟 | 运行 `build_ipa.sh` |
| 云 Mac | 租一台 Mac 虚拟机编译 |

---

## 常见问题

**Q: Actions 失败？**  
看日志里 xcodebuild 报错；确认仓库根目录就是 `GateTrade`（含 `GateTrade.xcodeproj`）。

**Q: 全能签装完打不开？**  
用全能签重新签名，Bundle ID 保持 `com.quant.gatetrade` 或改成你证书对应的 ID。

**Q: 7 天后失效？**  
个人证书限制，全能签里一键重签即可。
