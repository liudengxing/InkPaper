# Contributing to InkPaper

First off, thank you for considering contributing to InkPaper! 🎉

It's people like you that make InkPaper such a great tool for everyone.

---

## 📋 Table of Contents

- [Code of Conduct](#code-of-conduct)
- [How Can I Contribute?](#how-can-i-contribute)
  - [Reporting Bugs](#reporting-bugs)
  - [Suggesting Enhancements](#suggesting-enhancements)
  - [Pull Requests](#pull-requests)
- [Development Setup](#development-setup)
- [Style Guide](#style-guide)
  - [Git Commit Messages](#git-commit-messages)
  - [Dart Style Guide](#dart-style-guide)
- [Community](#community)

---

## 📜 Code of Conduct

This project and everyone participating in it is governed by the [InkPaper Code of Conduct](CODE_OF_CONDUCT.md). By participating, you are expected to uphold this code.

---

## 🤝 How Can I Contribute?

### Reporting Bugs

Before creating bug reports, please check the [existing issues](https://github.com/liudengxing/InkPaper/issues) as you might find that you don't need to create one.

#### How to Submit a Good Bug Report

Bugs are tracked as [GitHub issues](https://github.com/liudengxing/InkPaper/issues). When you are creating a bug report, please include as many details as possible:

- **Use a clear and descriptive title**
- **Describe the exact steps which reproduce the problem**
- **Provide specific examples**
- **Describe the behavior you observed** and explain what you expected to see
- **Include screenshots** if possible
- **Include your environment details**:
  - InkPaper version
  - Android 版本 / 设备系统版本
  - Device model
  - Whether you're using local mode or server sync

**Example:**

```markdown
**Bug**: 待办事项状态无法切换

**重现步骤**:
1. 创建新笔记
2. 添加待办事项：`- [ ] 测试任务`
3. 点击复选框
4. 状态没有变化

**预期行为**: 复选框应该变为选中状态，笔记内容更新为 `- [x] 测试任务`

**实际行为**: 点击后无反应

**环境**:
- InkPaper 版本: 1.1.0
- 设备: Pixel 7
- Android 版本: 14.0
- 模式: 本地模式

**截图**: [附上截图]
```

### Suggesting Enhancements

Enhancement suggestions are tracked as [GitHub issues](https://github.com/liudengxing/InkPaper/issues).

#### How to Submit a Good Enhancement Suggestion

- **Use a clear and descriptive title**
- **Provide a step-by-step description of the suggested enhancement**
- **Provide specific examples** to demonstrate the steps
- **Describe the current behavior** and **explain the behavior you would like to see**
- **Explain why this enhancement would be useful**

**Example:**

```markdown
**功能建议**: 支持笔记模板

**描述**: 
希望能够创建和使用笔记模板，例如：
- 日记模板
- 会议记录模板
- 读书笔记模板

**使用场景**:
用户经常需要创建格式相同的笔记（如每日日记），每次都要重新输入固定的格式很麻烦。

**期望功能**:
1. 在设置中可以创建模板
2. 新建笔记时可以选择模板
3. 一键应用模板到新笔记

**参考**:
类似 Notion、Obsidian 的模板功能
```

### Pull Requests

#### Before Submitting a Pull Request

1. **Check existing PRs** - Search the [pull requests](https://github.com/liudengxing/InkPaper/pulls) to see if the enhancement has already been suggested
2. **Discuss first** - For major changes, please open an issue first to discuss what you would like to change
3. **Fork the repo** - Create your own fork of the repository
4. **Create a branch** - Create a new branch for your feature or bugfix

#### Pull Request Process

1. **Update documentation** - Update the README.md and CHANGELOG.md with details of changes
2. **Follow the style guide** - Ensure your code follows the project's style guide
3. **Test your changes** - Test thoroughly on a real Android device
4. **Update tests** - Add or update tests as needed
5. **Run linter** - Run `flutter analyze` and fix any issues
6. **Format code** - Run `dart format lib/` before committing
7. **Write meaningful commits** - Follow the [commit message guidelines](#git-commit-messages)
8. **Create the PR** - Submit your pull request with a clear description

#### Pull Request Template

```markdown
## 📝 Description
<!-- 简要描述这个 PR 做了什么 -->

## 🎯 Related Issue
<!-- 关联的 Issue，如：Fixes #123 -->

## 🔄 Type of Change
- [ ] 🐛 Bug fix (non-breaking change which fixes an issue)
- [ ] ✨ New feature (non-breaking change which adds functionality)
- [ ] 💥 Breaking change (fix or feature that would cause existing functionality to not work as expected)
- [ ] 📝 Documentation update

## ✅ Checklist
- [ ] 我的代码遵循项目的代码风格
- [ ] 我已经进行了自我审查
- [ ] 我已经添加了注释，特别是在复杂的地方
- [ ] 我已经更新了相关文档
- [ ] 我的更改没有产生新的警告
- [ ] 我已经添加了测试来证明我的修复有效或功能正常
- [ ] 新的和现有的单元测试在本地通过
- [ ] 我已经在 Android 真机上测试过

## 📷 Screenshots (if applicable)
<!-- 如果是 UI 变更，请添加截图 -->

## 📱 Test Environment
- Device: 
- OS Version: 
- InkPaper Version: 
```

---

## 🛠️ Development Setup

### Prerequisites

- Flutter SDK 3.24.5+
- Dart SDK 3.9.2+
- Android: Android Studio 2023.1.1+ / Android SDK + JDK 17

### Setup Steps

```bash
# 1. Fork and clone the repository
git clone https://github.com/YOUR_USERNAME/InkPaper.git
cd InkPaper

# 2. Install dependencies
dart tool/inkpaper.dart deps

# 3. Check your setup
dart tool/inkpaper.dart doctor

# 4. Run verification
dart tool/inkpaper.dart verify

# 5. Run the app
flutter run

# 6. Format code
dart format lib/
```

Use the [Android build script](../scripts/BUILD_ANDROID.md) locally and in CI. It calls the Dart CLI for each target.

```bash
python scripts/build_android.py debug
python scripts/build_android.py device --verify
python scripts/build_android.py release --plan
```

See [release instructions](../README.md#发布) for CI, Android signing, and release workflow.

### Project Structure

```
lib/
├── config/         # 配置文件
├── l10n/           # 国际化资源
├── models/         # 数据模型
├── providers/      # 状态管理
├── routes/         # 路由配置
├── screens/        # 页面 UI
├── services/       # 业务逻辑层
├── themes/         # 主题样式
├── utils/          # 工具类
├── widgets/        # 自定义组件
└── main.dart       # 应用入口
```

---

## 本地联调节奏

同一批小需求可以连续实现。每项完成后记录改动范围和验收点，暂缓运行自动化测试和构建。

一批需求齐备后，在生成并安装真机包之前统一跑一次测试。优先覆盖本批改动及相关回归。跨模块改动或正式发布时运行全量测试，并按既有 CI 与发布要求验收。

已有 APK 可以直接安装用于对应版本的验证。尚未打包的源码改动要等下一次构建才能在设备上看到。

## 📖 Style Guide

### Changelog Entries

`CHANGELOG.md` 与 `CHANGELOG.en.md` 面向使用者，不面向开发者。新增条目遵循以下规则：

1. 只写用户能感知的变化，不出现文件名、类名、接口、算法、依赖版本、CI 配置、测试数量等技术信息。
2. 一条一件事，形如 `- **功能名**：说明。`，中文单条不超过 40 字（英文 120 字符），句末加句号。
3. 缺陷修复统一写「修复已知问题，提升软件稳定性，优化软件运行效率。」，不逐项展开。
4. 新增与优化逐条列出功能名称与用户可感知的价值，不写实现方式。
5. 分类固定为 `### 新增` / `### 优化` / `### 修复` / `### 移除`，顺序不变，没有内容的分类省略。
6. 只动构建、测试、依赖、CI 的版本，正文只写「本次为内部维护更新，使用体验无变化。」

English: entries describe only user-visible changes; bug fixes collapse into a single line
("Fixed known issues, improved stability and runtime efficiency."), while new features and
improvements are listed one per line with the value the user can feel.

### Documenting Pitfalls

When a problem takes more than a few minutes to diagnose, record it before moving on:

1. Document reproducible symptoms and fixes in the relevant public guide, such as
   the [developer setup and checks](../README.md#开发).
2. Update an existing entry when it already covers the same issue.

`CHANGELOG` is for users; these two files are for whoever touches the code next — including
your future self. Environment quirks (proxy shape, device ports, launcher caches) belong
here too, they are the most expensive to rediscover.

### Git Commit Messages

We follow the [Conventional Commits](https://www.conventionalcommits.org/) specification.

#### Format

```
<type>(<scope>): <subject>

<body>

<footer>
```

#### Types

- `feat`: 新功能
- `fix`: 修复bug
- `docs`: 文档更新
- `style`: 代码格式调整（不影响代码含义的更改，如空格、格式化等）
- `refactor`: 代码重构（既不修复bug也不添加新功能）
- `perf`: 性能优化
- `test`: 添加或修改测试
- `chore`: 构建过程或辅助工具的变动
- `ci`: CI/CD 相关更改

#### Examples

```bash
feat(todo): 添加待办事项功能

- 支持 Markdown 任务列表语法
- 实现交互式复选框组件
- 添加触觉反馈

Closes #123

---

fix(sync): 修复刷新后置顶状态丢失问题

改进数据合并逻辑，保留本地置顶状态

Fixes #456

---

docs: 更新 README 到 v1.1.0

添加待办事项和图片保存功能的介绍
```

### Dart Style Guide

#### 1. Follow Official Guidelines

- Follow the [Effective Dart](https://dart.dev/guides/language/effective-dart) guidelines
- Use `dart format` to format your code
- Run `flutter analyze` before committing

#### 2. Naming Conventions

```dart
// Classes: UpperCamelCase
class NoteCard extends StatelessWidget { }

// Variables, functions: lowerCamelCase
String noteTitle = 'Hello';
void saveNote() { }

// Constants: lowerCamelCase
const double defaultFontSize = 14.0;

// Private: prefix with underscore
String _privateVariable = '';
void _privateMethod() { }

// Files: lowercase_with_underscores
note_detail_screen.dart
```

#### 3. Comments

```dart
/// 📝 使用三斜杠注释公共 API
/// 
/// 详细说明...
/// 
/// Example:
/// ```dart
/// final note = Note(title: 'Hello');
/// ```
class Note { }

// 使用双斜杠注释实现细节
void _implementation() {
  // 实现逻辑
}
```

#### 4. Import Order

```dart
// 1. Dart SDK imports
import 'dart:async';
import 'dart:io';

// 2. Flutter imports
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';

// 3. Third-party packages
import 'package:provider/provider.dart';
import 'package:sqflite/sqflite.dart';

// 4. Local imports
import 'package:inkpaper/models/note_model.dart';
import 'package:inkpaper/services/database_service.dart';
```

#### 5. Code Organization

```dart
class MyWidget extends StatefulWidget {
  // 1. Static constants
  static const String routeName = '/my-widget';
  
  // 2. Final fields
  final String title;
  final Function? onTap;
  
  // 3. Constructor
  const MyWidget({
    Key? key,
    required this.title,
    this.onTap,
  }) : super(key: key);
  
  // 4. Override methods
  @override
  State<MyWidget> createState() => _MyWidgetState();
}

class _MyWidgetState extends State<MyWidget> {
  // 1. State variables
  bool _isLoading = false;
  
  // 2. Lifecycle methods
  @override
  void initState() {
    super.initState();
  }
  
  // 3. Build method
  @override
  Widget build(BuildContext context) {
    return Container();
  }
  
  // 4. Private methods
  void _loadData() {
    // Implementation
  }
  
  // 5. Dispose
  @override
  void dispose() {
    super.dispose();
  }
}
```

---

## 🌍 Community

- **GitHub Issues**: [https://github.com/liudengxing/InkPaper/issues](https://github.com/liudengxing/InkPaper/issues)
- **GitHub Discussions**: [https://github.com/liudengxing/InkPaper/discussions](https://github.com/liudengxing/InkPaper/discussions)
- **Email**: [rsbgbn@126.com](mailto:rsbgbn@126.com)
- **Website**: [https://inkpaper.cn](https://inkpaper.cn)

---

## 🙏 Thank You!

Thank you for contributing to InkPaper! Every contribution, no matter how small, helps make InkPaper better for everyone. 💙

---

<div align="center">

**Happy Coding!** 🚀

[Back to README](../README.md) · [View License](../LICENSE) · [Code of Conduct](CODE_OF_CONDUCT.md)

</div>
