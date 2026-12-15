# 伤寒背诵 iOS 原生应用（开发起始版）

## 当前版本
- 版本：0.2.0
- 技术：SwiftUI
- 最低系统：iOS 26（液态玻璃需 iOS 26+，配合 iPhone 17）
- 设备：iPhone + iPad（Universal）
- 条文：从此前的《伤寒论日课_灵动专注版.html》提取，当前内置 239 条记录。

## 已实现的起始功能
- 五个主入口：今日、条文、抽背、复习、我的
- 今日任务手动选择
- 独立全屏专注背诵界面
- 条文搜索与篇目筛选（筛选后保留数据原始顺序）
- 抽背池仅包含曾加入任务或已进入背诵状态的条文
- 熟练度、错题、收藏、笔记
- 到期复习的基础间隔规则
- 本地 JSON 学习记录保存、导入和导出

## 重要的数据约束
1. `records.json` 的数组顺序就是原 HTML 中 `RECORDS` 的顺序；不要按条文编号排序。
2. `id` 是原始条文编号，显示时直接使用，不生成新的连续编号。
3. `section` 与 `text` 按当前 HTML 数据保留；没有自动改字或校正 OCR。
4. 原 HTML 的资料备注提示部分字形可能需要与原 PDF/Word 对照。当前版本没有擅自修订这些字形。

## 在 Mac 上打开与编译
1. 将整个文件夹解压到 Mac。
2. 使用 Xcode 打开 `ShanghanRecitation.xcodeproj`。
3. 在项目 Target 的 Signing & Capabilities 中选择自己的 Team。
4. 将 Bundle Identifier 改为自己唯一的标识符（当前占位：`com.example.ShanghanRecitation`）。
5. 选择 Any iOS Device (arm64)，执行 Product > Archive。
6. 在 Organizer 中按 SideStore 兼容的签名/导出流程处理，再将 IPA 安装到设备。

本工作区不包含 Apple Developer 签名证书或私钥；因此此包是 Xcode 工程源码，不是已签名 IPA。需要在具备 Xcode 和签名环境的 Mac 上编译、签名。

## 下一阶段建议
- 核对 239 条条文与原始 Word/PDF，确认源文本字形与分段。
- 完成“方剂名称 → 相关原文”的专项抽背模式。
- 加入真正的填空挖空规则、逐句背诵、Anki/艾宾浩斯可配置算法。
- 完善 iPad 分栏界面、动态液态玻璃 Dock、提醒通知与数据迁移。
- 增加学习统计日历、复习队列管理与备份恢复确认。


## 0.2.0 Liquid Glass 适配
- 最低系统提到 iOS 26，全面启用 Liquid Glass：TabView/NavigationStack 系统级玻璃导航，卡片与输入用 .glassEffect，按钮用 .glass / .glassProminent。
- 专注背诵页的“不会 / 模糊 / 掌握”控件使用 `GlassEffectContainer` + `glassEffect(.regular.tint().interactive())` + `glassEffectID`，产生原生玻璃材质与形态过渡（无旧系统回退）。
- 内容卡片使用 `.glassEffect(.regular, in: RoundedRectangle)`，配合背景渐变产生通透玻璃质感，同时保证文字可读性。
- GitHub Actions 使用 `xcode-27` 云端 Runner（macOS 27 + Xcode 27，Apple Silicon/arm64）编译。最终 Liquid Glass 呈现以目标设备系统版本和实际 SDK 为准。

Apple 官方设计建议：优先使用系统标准导航和控件，谨慎使用自定义玻璃效果，并通过 GlassEffectContainer 组织多个玻璃元素。
