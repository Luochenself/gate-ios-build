@echo off
chcp 65001 >nul
cd /d "%~dp0"

echo.
echo ========================================
echo   推送 GitHub 并触发 IPA 云端打包
echo ========================================
echo.

where git >nul 2>&1
if errorlevel 1 (
  echo 未安装 Git，请先安装: https://git-scm.com/download/win
  pause
  exit /b 1
)

if not exist .git (
  git init
  git branch -M main
)

git add .
git diff --cached --quiet
if errorlevel 1 (
  git commit -m "GateTrade iOS app with GitHub Actions IPA build"
) else (
  echo 没有新改动，跳过 commit
)

echo.
set "REPO=https://github.com/Luochenself/GateTrade.git"
echo 默认仓库: %REPO%
echo 直接回车使用默认，或输入其他地址覆盖
set /p INPUT=GitHub 仓库地址: 
if not "%INPUT%"=="" set "REPO=%INPUT%"

git remote remove origin 2>nul
git remote add origin "%REPO%"
git push -u origin main

if errorlevel 1 (
  echo.
  echo 推送失败。常见原因:
  echo 1. GitHub 还没创建空仓库
  echo 2. 未登录 GitHub（会弹浏览器登录）
  echo 3. 仓库地址写错
  pause
  exit /b 1
)

echo.
echo ========================================
echo 推送成功！
echo.
echo 接下来在浏览器打开你的 GitHub 仓库:
echo   Actions -^> Build iOS IPA -^> Run workflow
echo.
echo 约 3~8 分钟后，进入该次运行 -^> Artifacts -^> 下载 GateTrade-ipa.zip
echo 解压得到 GateTrade.ipa，用全能签安装
echo ========================================
echo.
pause
